// Tree-walking interpreter for Wham: runs the syntax tree built by the parser,
// starting from main(). The type checker has already accepted the program, so
// this file only deals with values (and runtime errors like a bad list index).

#include "wham_ast.hpp"

#include <cinttypes>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <unordered_map>

#include <sys/wait.h>
#include <unistd.h>

/* ---- node storage ---- */

static std::vector<std::unique_ptr<Expr> > expr_pool;
static std::vector<std::unique_ptr<Stmt> > stmt_pool;
static std::vector<std::unique_ptr<Function> > function_pool;
static std::unordered_map<std::string, Function *> program;   // functions by full name
static std::vector<Stmt *> global_consts;                      // top-level consts, in order

Expr *new_expr(ExprKind kind, int type) {
	expr_pool.emplace_back(new Expr());
	Expr *e = expr_pool.back().get();
	e->kind = kind;
	e->type = type;
	return e;
}

Stmt *new_stmt(StmtKind kind) {
	stmt_pool.emplace_back(new Stmt());
	Stmt *s = stmt_pool.back().get();
	s->kind = kind;
	return s;
}

Function *new_function(void) {
	function_pool.emplace_back(new Function());
	return function_pool.back().get();
}

void wham_register_function(Function *f) { program[f->name] = f; }
void wham_add_global(Stmt *s) { global_consts.push_back(s); }

void wham_reset_program(void) {
	program.clear();
	global_consts.clear();
	expr_pool.clear();
	stmt_pool.clear();
	function_pool.clear();
}

/* ---- errors ---- */

static void runtime_error(const char *fmt, ...) {
	fflush(stdout);
	va_list ap;
	va_start(ap, fmt);
	fprintf(stderr, "runtime error: ");
	vfprintf(stderr, fmt, ap);
	fprintf(stderr, "\n");
	va_end(ap);
	exit(1);
}

/* ---- numbers ---- */

static bool is_signed_int(int t) {
	return t == WT_INT || t == WT_INT32 || t == WT_INT64 || t == WT_LIT_INT;
}

// int and uint are as wide as a pointer: 32 or 64 bits depending on the system
static const bool word32 = sizeof(void *) == 4;

static uint64_t sign_extend32(uint64_t bits) {
	return (uint64_t)(int64_t)(int32_t)(uint32_t)bits;
}

// cut an integer result down to the width of its type (wrapping like Go)
static uint64_t wrap(int t, uint64_t bits) {
	switch (t) {
		case WT_INT32:  return sign_extend32(bits);
		case WT_INT:    return word32 ? sign_extend32(bits) : bits;
		case WT_UINT32: return bits & 0xffffffffu;
		case WT_UINT:   return word32 ? (bits & 0xffffffffu) : bits;
		case WT_BYTE:   return bits & 0xffu;
	}
	return bits;   // int64, uint64, integer literals
}

static Value make_bool(bool b) {
	Value v;
	v.type = WT_BOOL;
	v.u = b ? 1 : 0;
	return v;
}

static Value make_string(const std::string &s) {
	Value v;
	v.type = WT_STRING;
	v.s = s;
	return v;
}

// the value every variable starts with: 0, 0.0, false, "", an empty list, or a struct of those
static Value zero_value(int t) {
	Value v;
	v.type = t;
	if (is_struct(t))
		for (const auto &f : wham_struct_fields(t))
			v.elems.push_back(zero_value(f.second));
	return v;
}

// make a value fit the type it is stored as (number literals adapt to their target)
static Value convert(const Value &v, int target) {
	if (v.type == target || target < 0 || target == WT_VOID) return v;
	Value r;
	r.type = target;
	if (is_float(target)) {
		r.f = is_integer(v.type) ? (double)(int64_t)v.u : v.f;
	} else if (is_integer(target)) {
		r.u = wrap(target, v.u);
	} else if (target >= WT_LIST_BASE) {
		int elem = wham_list_elem(target);
		for (const Value &e : v.elems) r.elems.push_back(convert(e, elem));
	} else {
		r = v;   // the type checker only lets the same type through here
		r.type = target;
	}
	return r;
}

/* ---- text ---- */

// shortest text that reads back as the same float: 6.7 (not 6.70000000000000018),
// 6700 (not 6.7e+03); only very large or very small numbers use an exponent
static std::string format_float(double d) {
	if (!std::isfinite(d)) return std::isnan(d) ? "NaN" : (d > 0 ? "+Inf" : "-Inf");

	char buf[512];
	int digits = 1;
	for (; digits < 17; digits++) {
		snprintf(buf, sizeof buf, "%.*e", digits - 1, d);
		if (strtod(buf, NULL) == d) break;
	}
	snprintf(buf, sizeof buf, "%.*e", digits - 1, d);
	int exponent = atoi(strchr(buf, 'e') + 1);

	if (exponent < -4 || exponent >= 21) {
		snprintf(buf, sizeof buf, "%.*g", digits, d);
	} else {
		int decimals = digits - 1 - exponent;
		snprintf(buf, sizeof buf, "%.*f", decimals > 0 ? decimals : 0, d);
	}
	return buf;
}

// how a value looks inside "${...}" or a command
static std::string to_text(const Value &v) {
	char buf[32];
	if (is_integer(v.type)) {
		if (is_signed_int(v.type)) snprintf(buf, sizeof buf, "%" PRId64, (int64_t)v.u);
		else                       snprintf(buf, sizeof buf, "%" PRIu64, v.u);
		return buf;
	}
	if (is_float(v.type))    return format_float(v.f);
	if (v.type == WT_BOOL)   return v.u ? "true" : "false";
	if (v.type == WT_STRING) return v.s;
	return "?";   // structs and lists are rejected by the type checker
}

/* ---- frames ---- */

// what a statement asks the code around it to do
enum Flow { FLOW_NONE, FLOW_BREAK, FLOW_CONTINUE, FLOW_RETURN };

// one function call: its variables (one map per open block) and how it is exiting
struct Frame {
	std::vector<std::unordered_map<std::string, Value> > scopes;
	Flow flow = FLOW_NONE;
	Value result;
};

static std::unordered_map<std::string, Value> globals;   // top-level constants

static Value eval(Expr *e, Frame &f);
static void exec(Stmt *s, Frame &f);

static Value *find_var(Frame &f, const std::string &name) {
	for (auto it = f.scopes.rbegin(); it != f.scopes.rend(); ++it) {
		auto found = it->find(name);
		if (found != it->end()) return &found->second;
	}
	auto g = globals.find(name);
	return g != globals.end() ? &g->second : NULL;
}

static Value &var_ref(Frame &f, const std::string &name) {
	Value *v = find_var(f, name);
	if (!v) runtime_error("variable '%s' has no value", name.c_str());
	return *v;
}

// a list/string index as a position, checked against the length
static size_t position(const Value &idx, size_t len, bool allow_end, const char *what) {
	if (is_signed_int(idx.type) && (int64_t)idx.u < 0)
		runtime_error("%s %" PRId64 " is negative", what, (int64_t)idx.u);
	if (idx.u > len || (!allow_end && idx.u == len))
		runtime_error("%s %" PRIu64 " is out of range (length %zu)", what, idx.u, len);
	return (size_t)idx.u;
}

// the variable, field or list element an expression names (for assignment)
static Value &ref(Expr *e, Frame &f) {
	switch (e->kind) {
		case E_VAR:
			return var_ref(f, e->name);
		case E_FIELD:
			return ref(e->a, f).elems[e->field];
		case E_INDEX: {
			Value idx = eval(e->b, f);
			Value &list = ref(e->a, f);
			return list.elems[position(idx, list.elems.size(), false, "index")];
		}
		default:
			runtime_error("internal: cannot assign to this expression");
			return var_ref(f, "");
	}
}

// like eval, but without copying when the expression is a variable path
// (so `list[i]` doesn't copy the whole list); NULL if it isn't one
static const Value *peek(Expr *e, Frame &f) {
	switch (e->kind) {
		case E_VAR:
			return find_var(f, e->name);
		case E_FIELD: {
			const Value *obj = peek(e->a, f);
			return obj ? &obj->elems[e->field] : NULL;
		}
		case E_INDEX: {
			if (e->a->type == WT_STRING) return NULL;
			const Value *list = peek(e->a, f);
			if (!list) return NULL;
			Value idx = eval(e->b, f);
			return &list->elems[position(idx, list->elems.size(), false, "index")];
		}
		default:
			return NULL;
	}
}

static std::string interpolate(const std::vector<Part> &parts, Frame &f) {
	std::string out;
	for (const Part &p : parts)
		out += p.expr ? to_text(eval(p.expr, f)) : p.text;
	return out;
}

/* ---- operators ---- */

static bool values_equal(const Value &a, const Value &b) {
	if (is_struct(a.type) || is_list(a.type)) {
		if (a.elems.size() != b.elems.size()) return false;
		for (size_t i = 0; i < a.elems.size(); i++)
			if (!values_equal(a.elems[i], b.elems[i])) return false;
		return true;
	}
	if (a.type == WT_STRING) return a.s == b.s;
	if (is_float(a.type))    return a.f == b.f;
	return a.u == b.u;
}

// == != < <= > >=, both sides already of type t
static bool compare(OpKind op, int t, const Value &a, const Value &b) {
	if (op == OP_EQ) return values_equal(a, b);
	if (op == OP_NE) return !values_equal(a, b);

	bool lt, gt;
	if (t == WT_STRING)        { lt = a.s < b.s; gt = a.s > b.s; }
	else if (is_float(t))      { lt = a.f < b.f; gt = a.f > b.f; }
	else if (is_signed_int(t)) { lt = (int64_t)a.u < (int64_t)b.u; gt = (int64_t)a.u > (int64_t)b.u; }
	else                       { lt = a.u < b.u; gt = a.u > b.u; }

	switch (op) {
		case OP_LT: return lt;
		case OP_LE: return !gt;
		case OP_GT: return gt;
		case OP_GE: return !lt;
		default:    return false;
	}
}

// + - * / % & | ^, both sides already of type t
static Value arith(OpKind op, int t, const Value &a, const Value &b) {
	Value r;
	r.type = t;

	if (t == WT_STRING) {          // only + is allowed on strings
		r.s = a.s + b.s;
		return r;
	}

	if (is_float(t)) {
		double x = a.f, y = b.f;
		switch (op) {
			case OP_ADD: r.f = x + y; break;
			case OP_SUB: r.f = x - y; break;
			case OP_MUL: r.f = x * y; break;
			case OP_DIV: r.f = x / y; break;   // x / 0.0 gives Inf, like Go
			case OP_MOD: r.f = std::fmod(x, y); break;
			default: break;
		}
		return r;
	}

	// integers: computed on 64-bit unsigned bits (wraps instead of overflowing), then cut to size
	uint64_t x = a.u, y = b.u, z = 0;
	switch (op) {
		case OP_ADD:  z = x + y; break;
		case OP_SUB:  z = x - y; break;
		case OP_MUL:  z = x * y; break;
		case OP_BAND: z = x & y; break;
		case OP_BOR:  z = x | y; break;
		case OP_BXOR: z = x ^ y; break;
		case OP_DIV:
		case OP_MOD:
			if (y == 0) runtime_error("integer division by zero");
			if (is_signed_int(t)) {
				int64_t sx = (int64_t)x, sy = (int64_t)y;
				if (sy == -1)   // avoids the INT64_MIN / -1 overflow
					z = (op == OP_DIV) ? (uint64_t)0 - x : 0;
				else
					z = (uint64_t)(op == OP_DIV ? sx / sy : sx % sy);
			} else {
				z = (op == OP_DIV) ? x / y : x % y;
			}
			break;
		default: break;
	}
	r.u = wrap(t, z);
	return r;
}

// << >>: the result has the left side's type t
static Value shift(OpKind op, int t, const Value &a, const Value &b) {
	if (is_signed_int(b.type) && (int64_t)b.u < 0)
		runtime_error("negative shift amount %" PRId64, (int64_t)b.u);

	uint64_t n = b.u, x = a.u, z;
	if (op == OP_SHL)          z = (n >= 64) ? 0 : x << n;
	else if (is_signed_int(t)) z = (uint64_t)((int64_t)x >> (n >= 64 ? 63 : n));   // keeps the sign
	else                       z = (n >= 64) ? 0 : x >> n;

	Value r;
	r.type = t;
	r.u = wrap(t, z);
	return r;
}

/* ---- calls ---- */

// Deep recursion would overflow the C++ stack and crash, so calls stop with an
// error once this much of it is in use (each Wham call takes roughly 1-3 KB).
#ifdef _WIN32
static const uintptr_t stack_budget = 768 * 1024;         // main-thread stack is 1 MB by default
#else
static const uintptr_t stack_budget = 6 * 1024 * 1024;    // main-thread stack is usually 8 MB
#endif
static uintptr_t stack_base = 0;                          // set by wham_run

static Value call(Expr *e, Frame &caller) {
	auto it = program.find(e->name);
	if (it == program.end()) runtime_error("internal: function '%s' was not found", e->name.c_str());
	Function *fn = it->second;

	Frame frame;
	frame.scopes.emplace_back();
	for (size_t i = 0; i < e->args.size(); i++) {
		Value arg = eval(e->args[i], caller);
		if (caller.flow != FLOW_NONE) return Value();
		frame.scopes.back()[fn->params[i].first] = convert(arg, fn->params[i].second);
	}

	char here;
	uintptr_t now = (uintptr_t)&here;
	uintptr_t used = stack_base > now ? stack_base - now : now - stack_base;
	if (used > stack_budget)
		runtime_error("too many nested calls (infinite recursion in '%s'?)", fn->name.c_str());

	eval(fn->body, frame);

	if (fn->ret < 0) return Value();   // WT_VOID
	if (frame.flow != FLOW_RETURN)
		runtime_error("function '%s' ended without returning a value", fn->name.c_str());
	return frame.result;
}

/* ---- expressions ---- */

static Value eval_binary(Expr *e, Frame &f) {
	// && and || only evaluate the right side when needed
	if (e->op == OP_AND || e->op == OP_OR) {
		Value a = eval(e->a, f);
		if (f.flow != FLOW_NONE) return Value();
		if ((e->op == OP_AND) != (a.u != 0)) return make_bool(a.u != 0);
		Value b = eval(e->b, f);
		return make_bool(b.u != 0);
	}

	Value a = eval(e->a, f);
	if (f.flow != FLOW_NONE) return Value();
	Value b = eval(e->b, f);
	if (f.flow != FLOW_NONE) return Value();

	if (e->op == OP_SHL || e->op == OP_SHR)
		return shift(e->op, e->type, convert(a, e->type), b);

	int t = e->operand_type;
	a = convert(a, t);
	b = convert(b, t);
	if (e->op >= OP_EQ && e->op <= OP_GE)
		return make_bool(compare(e->op, t, a, b));
	return arith(e->op, t, a, b);
}

static Value eval_index(Expr *e, Frame &f) {
	if (e->a->type == WT_STRING) {
		Value s = eval(e->a, f);
		Value idx = eval(e->b, f);
		Value r;
		r.type = WT_BYTE;
		r.u = (unsigned char)s.s[position(idx, s.s.size(), false, "index")];
		return r;
	}
	const Value *list = peek(e->a, f);
	Value tmp;
	if (!list) { tmp = eval(e->a, f); list = &tmp; }
	Value idx = eval(e->b, f);
	return list->elems[position(idx, list->elems.size(), false, "index")];
}

static Value eval_slice(Expr *e, Frame &f) {
	const Value *obj = peek(e->a, f);
	Value tmp;
	if (!obj) { tmp = eval(e->a, f); obj = &tmp; }
	size_t len = obj->type == WT_STRING ? obj->s.size() : obj->elems.size();

	size_t from = 0, to = len;
	if (e->b) from = position(eval(e->b, f), len, true, "slice start");
	if (e->c) to = position(eval(e->c, f), len, true, "slice end");
	if (from > to) runtime_error("slice start %zu is after its end %zu", from, to);

	Value r;
	r.type = obj->type;
	if (obj->type == WT_STRING) r.s = obj->s.substr(from, to - from);
	else r.elems.assign(obj->elems.begin() + from, obj->elems.begin() + to);
	return r;
}

static Value eval_match(Expr *e, Frame &f) {
	Value subject = eval(e->a, f);
	if (f.flow != FLOW_NONE) return Value();
	for (const MatchArm &arm : e->arms) {
		if (arm.wildcard ||
		    values_equal(convert(subject, arm.compare_type), convert(arm.pattern, arm.compare_type)))
			return eval(arm.body, f);
	}
	return Value();   // not reached: the type checker requires a _ arm
}

// { statements; value }
static Value eval_block(Expr *e, Frame &f) {
	f.scopes.emplace_back();
	Value r;
	for (Stmt *s : e->stmts) {
		exec(s, f);
		if (f.flow != FLOW_NONE) break;
	}
	if (f.flow == FLOW_NONE && e->tail) r = eval(e->tail, f);
	f.scopes.pop_back();
	return r;
}

static Value eval(Expr *e, Frame &f) {
	switch (e->kind) {
		case E_LIT:
			return e->lit;

		case E_STR:
			return make_string(interpolate(e->parts, f));

		case E_VAR:
			return var_ref(f, e->name);

		case E_FIELD: {
			const Value *obj = peek(e->a, f);
			if (obj) return obj->elems[e->field];
			return eval(e->a, f).elems[e->field];
		}

		case E_INDEX:
			return eval_index(e, f);

		case E_SLICE:
			return eval_slice(e, f);

		case E_CALL:
			return call(e, f);

		case E_LIST: {
			Value v;
			v.type = e->type;
			for (Expr *x : e->args) {
				v.elems.push_back(eval(x, f));
				if (f.flow != FLOW_NONE) return Value();
			}
			if (e->type >= WT_LIST_BASE) v = convert(v, e->type);   // makes elements the list's element type
			return v;
		}

		case E_UNARY: {
			Value v = eval(e->a, f);
			if (e->op == OP_NOT) return make_bool(!v.u);
			if (e->op == OP_NEG) {
				if (is_float(v.type)) v.f = -v.f;
				else                  v.u = wrap(v.type, (uint64_t)0 - v.u);
			}
			return v;
		}

		case E_BINARY:
			return eval_binary(e, f);

		case E_IF: {
			Value cond = eval(e->a, f);
			if (f.flow != FLOW_NONE) return Value();
			if (cond.u) return eval(e->b, f);
			if (e->c) return eval(e->c, f);
			return Value();
		}

		case E_MATCH:
			return eval_match(e, f);

		case E_BLOCK:
			return eval_block(e, f);
	}
	return Value();
}

/* ---- commands and input ---- */

// output of $(...) style captures loses its trailing newlines, like in bash
static std::string trim_newlines(std::string s) {
	while (!s.empty() && (s.back() == '\n' || s.back() == '\r')) s.pop_back();
	return s;
}

// The text of a command, for the shell. Each ${name} is handed over as an
// environment variable (WHAM_1, WHAM_2, ...) and written as ${WHAM_n}, so the
// shell expands it like a bash variable: a value with spaces, quotes, $ or
// newlines is never re-read as shell code, and "${x}" keeps it as one word.
// The variables are removed again by clear_command_env.
static int command_vars = 0;

static std::string command_text(const std::vector<Part> &parts, Frame &f) {
	std::string out;
	for (const Part &p : parts) {
		if (!p.expr) {
			out += p.text;
			continue;
		}
		std::string name = "WHAM_" + std::to_string(++command_vars);
		setenv(name.c_str(), to_text(eval(p.expr, f)).c_str(), 1);
		out += "${" + name + "}";
	}
	return out;
}

static void clear_command_env(void) {
	for (; command_vars > 0; command_vars--)
		unsetenv(("WHAM_" + std::to_string(command_vars)).c_str());
}

// <~ command: runs through /bin/sh; its output goes straight to our stdout
static void run_command(const std::string &cmd) {
	fflush(stdout);   // keep our own output in order with the command's
	if (std::system(cmd.c_str()) == -1)
		runtime_error("could not start a shell to run: %s", cmd.c_str());
}

// <~& command: started in the background; the program doesn't wait for it
static void run_background(const std::string &cmd) {
	run_command("( " + cmd + "\n) &");
}

static std::string read_file(const char *path) {
	std::string out;
	FILE *fp = fopen(path, "rb");
	if (!fp) return out;
	char buf[4096];
	size_t n;
	while ((n = fread(buf, 1, sizeof buf, fp)) > 0) out.append(buf, n);
	fclose(fp);
	return out;
}

// <~= command: runs it and returns cmdResponse { code, stdout, stderr }
static Value capture(const std::string &cmd) {
	char err_path[] = "/tmp/wham_stderr_XXXXXX";
	int fd = mkstemp(err_path);
	if (fd < 0) runtime_error("could not create a temporary file for the command's stderr");
	close(fd);

	std::string full = "{ " + cmd + "\n} 2>'" + err_path + "'";
	fflush(stdout);
	FILE *p = popen(full.c_str(), "r");
	if (!p) {
		unlink(err_path);
		runtime_error("could not start a shell to run: %s", cmd.c_str());
	}
	std::string out;
	char buf[4096];
	size_t n;
	while ((n = fread(buf, 1, sizeof buf, p)) > 0) out.append(buf, n);
	int status = pclose(p);
	int code = status == -1 ? -1 : WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);

	std::string err = read_file(err_path);
	unlink(err_path);

	Value r = zero_value(wham_cmd_response_type());
	r.elems[0].u = wrap(WT_INT, (uint64_t)(int64_t)code);
	r.elems[1].s = trim_newlines(out);
	r.elems[2].s = trim_newlines(err);
	return r;
}

// ~> : one line (without its newline), n bytes, or everything; "" at the end of input
static std::string read_input(int mode, uint64_t count) {
	fflush(stdout);   // show any prompt first
	std::string s;
	int c;
	if (mode == READ_LINE) {
		while ((c = getchar()) != EOF && c != '\n') s += (char)c;
		if (!s.empty() && s.back() == '\r') s.pop_back();
	} else if (mode == READ_BYTES) {
		while (s.size() < count && (c = getchar()) != EOF) s += (char)c;
	} else {
		while ((c = getchar()) != EOF) s += (char)c;
	}
	return s;
}

/* ---- statements ---- */

static void declare(Frame &f, const std::string &name, const Value &v) {
	f.scopes.back()[name] = v;
}

static void exec_for(Stmt *s, Frame &f) {
	f.scopes.emplace_back();   // for the variables of the loop's first part
	if (s->init) exec(s->init, f);
	while (f.flow == FLOW_NONE) {
		if (s->expr) {
			Value cond = eval(s->expr, f);
			if (f.flow != FLOW_NONE || !cond.u) break;
		}
		eval(s->body, f);
		if (f.flow == FLOW_BREAK)    { f.flow = FLOW_NONE; break; }
		if (f.flow == FLOW_CONTINUE) f.flow = FLOW_NONE;
		if (f.flow == FLOW_RETURN)   break;
		if (s->post) exec(s->post, f);
	}
	f.scopes.pop_back();
}

static void exec(Stmt *s, Frame &f) {
	switch (s->kind) {
		case S_DECL:
		case S_CONST: {
			Value v = s->expr ? convert(eval(s->expr, f), s->type) : zero_value(s->type);
			if (f.flow == FLOW_NONE) declare(f, s->name, v);
			break;
		}

		case S_STRUCT_INIT: {
			Value v = zero_value(s->type);
			for (const FieldInit &in : s->inits) {
				v.elems[in.field] = convert(eval(in.value, f), in.type);
				if (f.flow != FLOW_NONE) return;
			}
			declare(f, s->name, v);
			break;
		}

		case S_ASSIGN: {
			Value v = convert(eval(s->expr, f), s->target->type);
			if (f.flow == FLOW_NONE) ref(s->target, f) = v;
			break;
		}

		case S_COMPOUND: {
			Value rhs = eval(s->expr, f);
			if (f.flow != FLOW_NONE) return;
			Value &dst = ref(s->target, f);
			Value r = arith(s->op, s->op_type, convert(dst, s->op_type), convert(rhs, s->op_type));
			dst = convert(r, s->target->type);
			break;
		}

		case S_STEP: {
			Value &dst = ref(s->target, f);
			dst.u = wrap(dst.type, s->op == OP_ADD ? dst.u + 1 : dst.u - 1);
			break;
		}

		case S_EXPR:
			eval(s->expr, f);
			break;

		case S_RETURN:
			if (s->expr) {
				Value v = eval(s->expr, f);
				if (f.flow != FLOW_NONE) return;
				f.result = convert(v, s->type);
			}
			f.flow = FLOW_RETURN;
			break;

		case S_CMD:
			run_command(command_text(s->parts, f));
			clear_command_env();
			break;

		case S_CMD_BG:
			run_background(command_text(s->parts, f));
			clear_command_env();
			break;

		case S_CAPTURE: {
			Value r = capture(command_text(s->parts, f));
			clear_command_env();
			if (!s->name.empty()) declare(f, s->name, r);
			else ref(s->target, f) = r;
			break;
		}

		case S_READ: {
			uint64_t count = 0;
			if (s->read_mode == READ_BYTES) {
				Value n = eval(s->expr, f);
				if (is_signed_int(n.type) && (int64_t)n.u < 0)
					runtime_error("'~>' cannot read a negative number of bytes (%" PRId64 ")", (int64_t)n.u);
				count = n.u;
			}
			ref(s->target, f) = make_string(read_input(s->read_mode, count));
			break;
		}

		case S_FOR:
			exec_for(s, f);
			break;

		case S_BREAK:
			f.flow = FLOW_BREAK;
			break;

		case S_CONTINUE:
			f.flow = FLOW_CONTINUE;
			break;
	}
}

/* ---- entry point ---- */

int wham_run(void) {
	char base;
	stack_base = (uintptr_t)&base;

	// top-level constants, in the order they were written
	globals.clear();
	Frame top;
	top.scopes.emplace_back();
	for (Stmt *s : global_consts)
		globals[s->name] = convert(eval(s->expr, top), s->type);

	auto it = program.find("main");
	if (it == program.end()) {
		fprintf(stderr, "error: no entry point: the program must define 'func main()'\n");
		return 1;
	}
	Frame frame;
	frame.scopes.emplace_back();
	eval(it->second->body, frame);
	fflush(stdout);
	return 0;
}
