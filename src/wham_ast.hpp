// Syntax tree, runtime values and interpreter entry points for Wham.
// The parser (wham_parse.y) type-checks the program and builds this tree;
// the interpreter (wham_interp.cpp) runs it starting from main().
#pragma once

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

// types of variables and expressions.
// WT_LIT_INT / WT_LIT_FLOAT are the types of bare number literals; they
// adapt to the type they are used with (e.g. `byte b = 5`, `float f = 3`).
enum WhamType {
	WT_STRING, WT_INT, WT_INT32, WT_INT64,
	WT_UINT, WT_UINT32, WT_UINT64,
	WT_FLOAT, WT_BOOL, WT_BYTE,
	WT_LIT_INT, WT_LIT_FLOAT,
	WT_VOID,                      // no value: a call to a function with no return type, an if without else, ...
	WT_MIXED,                     // an if/match whose branches give different types
	WT_MODULE,                    // the name of an imported module (only usable before a '.')
	WT_EMPTY_LIST,                // the literal [], fits any list type
	WT_STRUCT_BASE = 100,         // struct types are WT_STRUCT_BASE + their index
	WT_LIST_BASE = 100000         // list types are WT_LIST_BASE + their index in the list type table
};

inline bool is_integer(int t) {
	switch (t) {
		case WT_INT: case WT_INT32: case WT_INT64:
		case WT_UINT: case WT_UINT32: case WT_UINT64:
		case WT_BYTE: case WT_LIT_INT:
			return true;
	}
	return false;
}
inline bool is_unsigned(int t) { return t == WT_UINT || t == WT_UINT32 || t == WT_UINT64 || t == WT_BYTE; }
inline bool is_float(int t)    { return t == WT_FLOAT || t == WT_LIT_FLOAT; }
inline bool is_numeric(int t)  { return is_integer(t) || is_float(t); }
inline bool is_struct(int t)   { return t >= WT_STRUCT_BASE && t < WT_LIST_BASE; }
inline bool is_list(int t)     { return t >= WT_LIST_BASE || t == WT_EMPTY_LIST; }

// ---- runtime values ----

struct Value {
	int type = WT_VOID;
	uint64_t u = 0;              // every integer type (two's complement bits) and bool (0/1)
	double f = 0;                // float
	std::string s;               // string
	std::vector<Value> elems;    // struct fields (in declaration order) or list elements
};

// ---- syntax tree ----

enum OpKind {
	OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_MOD,
	OP_SHL, OP_SHR, OP_BAND, OP_BOR, OP_BXOR,
	OP_EQ, OP_NE, OP_LT, OP_LE, OP_GT, OP_GE,
	OP_AND, OP_OR,
	OP_NOT, OP_NEG, OP_POS
};

struct Expr;
struct Stmt;

// a piece of a string literal or command: plain text, or ${path} when expr is set
struct Part {
	std::string text;
	Expr *expr = nullptr;
};

struct MatchArm {
	bool wildcard = false;       // _
	Value pattern;
	int compare_type = -1;       // type the subject and pattern are compared in
	Expr *body = nullptr;
};

enum ExprKind {
	E_LIT, E_STR, E_VAR, E_FIELD, E_INDEX, E_SLICE, E_CALL, E_LIST,
	E_BINARY, E_UNARY, E_IF, E_MATCH, E_BLOCK
};

struct Expr {
	ExprKind kind;
	int type = -1;               // static type from the type checker
	OpKind op = OP_ADD;          // E_BINARY, E_UNARY
	int operand_type = -1;       // E_BINARY: type both sides are converted to before the operation
	Expr *a = nullptr;           // operand; E_FIELD/E_INDEX/E_SLICE: the struct, list or string; E_IF/E_MATCH: condition / subject
	Expr *b = nullptr;           // operand; E_INDEX: index; E_SLICE: start (may be NULL); E_IF: then block
	Expr *c = nullptr;           // E_SLICE: end (may be NULL); E_IF: else block / else-if (may be NULL)
	Value lit;                   // E_LIT
	std::string name;            // E_VAR: variable (globals: full name like "drip.NAME"), E_CALL: function
	int field = -1;              // E_FIELD: field index
	std::vector<Expr *> args;    // E_CALL arguments, E_LIST elements
	std::vector<Part> parts;     // E_STR
	std::vector<MatchArm> arms;  // E_MATCH
	std::vector<Stmt *> stmts;   // E_BLOCK
	Expr *tail = nullptr;        // E_BLOCK: the value on its last line, if any
};

struct FieldInit {
	int field;                   // index in the struct
	int type;                    // field type
	Expr *value;
};

enum StmtKind {
	S_DECL, S_CONST, S_STRUCT_INIT, S_ASSIGN, S_COMPOUND, S_STEP, S_EXPR, S_RETURN,
	S_CMD, S_CMD_BG, S_CAPTURE, S_READ, S_FOR, S_BREAK, S_CONTINUE
};

enum ReadMode { READ_LINE, READ_BYTES, READ_ALL };

struct Stmt {
	StmtKind kind;
	std::string name;            // S_DECL, S_CONST, S_STRUCT_INIT, S_CAPTURE: the new variable ("" if S_CAPTURE assigns)
	int type = -1;               // ... and its type; S_RETURN: the function's return type
	Expr *expr = nullptr;        // value; S_FOR: condition (NULL = forever); S_READ: byte count
	Expr *target = nullptr;      // S_ASSIGN, S_COMPOUND, S_STEP, S_CAPTURE (assigning), S_READ
	OpKind op = OP_ADD;          // S_COMPOUND: the arithmetic; S_STEP: OP_ADD (++) or OP_SUB (--)
	int op_type = -1;            // S_COMPOUND: type the arithmetic is done in
	std::vector<FieldInit> inits;// S_STRUCT_INIT
	std::vector<Part> parts;     // S_CMD, S_CMD_BG, S_CAPTURE
	int read_mode = READ_LINE;   // S_READ
	Stmt *init = nullptr;        // S_FOR
	Stmt *post = nullptr;        // S_FOR
	Expr *body = nullptr;        // S_FOR: an E_BLOCK
};

struct Function {
	std::string name;            // full name ("check" or "drip.check")
	std::vector<std::pair<std::string, int> > params;   // name, type
	int ret = -1;                                        // -1 = no return type
	Expr *body = nullptr;                                // E_BLOCK
};

// ---- defined in wham_interp.cpp ----

// nodes are owned by the interpreter and freed by wham_reset_program()
Expr *new_expr(ExprKind kind, int type);
Stmt *new_stmt(StmtKind kind);
Function *new_function(void);

void wham_register_function(Function *f);
void wham_add_global(Stmt *s);          // a top-level const, initialized before main() runs
void wham_reset_program(void);

// runs main(); returns the process exit code (0 on success)
int wham_run(void);

// ---- defined in wham_parse.y ----

const std::vector<std::pair<std::string, int> > &wham_struct_fields(int stype);
int wham_list_elem(int list_type);
int wham_cmd_response_type(void);
void wham_module_done(void);            // the lexer reached the end of an imported file

// ---- defined in wham_scan.l ----

// file that relative imports are resolved against (default: the current directory)
void wham_set_source_path(const char *path);
// continue reading from an imported file; false if it can't be opened
bool wham_lexer_include(const char *path);
