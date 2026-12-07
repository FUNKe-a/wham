%{
	#include <cctype>
	#include <cstdlib>
	#include <iostream>
	#include <string>
	#include <unordered_map>
	#include <set>
	#include <vector>
	#include <deque>
	#include <utility>

	extern int yylex(void);
	extern int yyparse();

	void yyerror(const char *s);
%}

%code requires {
    #include <cstdint>
    #include <cstdio>
	#include <cstring>

	// WhamType, the syntax tree and the interpreter entry points
	#include "wham_ast.hpp"

	// what kind of expression a value came from; decides whether it may stand alone as a statement
	enum ValueKind { K_NONE, K_VALUE, K_CALL, K_IF, K_MATCH };

	// semantic value of an expression
	struct EVal {
		int type;          // WhamType, -1 after an error
		int kind;          // ValueKind
		bool lv;           // can be assigned to
		bool cnst;         // is (part of) a constant
		const char *text;  // "p.x", "list[...]" for messages (module name for WT_MODULE); NULL if not a variable path
		Expr *node;        // syntax tree
	};

	// semantic value of the inside of a string literal or command
	struct PartsVal {
		int pieces;
		int interps;               // how many ${...}
		std::vector<Part> *list;   // the pieces; whoever uses them deletes the vector
	};

	// clears the symbol table and the parsed program (they persist across yyparse() calls otherwise)
	void wham_reset_symbols(void);

	// clears the scanner's line state (defined in wham_scan.l)
	void wham_reset_lexer(void);
}

%code {
	static EVal ev(int type, int kind = K_VALUE, Expr *node = NULL) {
		EVal e;
		e.type = type;
		e.kind = kind;
		e.lv = false;
		e.cnst = false;
		e.text = NULL;
		e.node = node;
		return e;
	}
	static const EVal ERR = ev(-1);
	static EVal no_value(void) { return ev(WT_VOID, K_NONE); }

	// Helpers return ERR / NULL / false / -1 after printing an error.
	// Functions taking a `char *name` take ownership of it and free it.
	static bool  check_not_top_level(const char *name);   // does not free `name`
	static Stmt *declare_var(char *name, int type, const EVal *init /* NULL = none */);
	static Stmt *declare_const(char *name, int type, const EVal &init);
	static EVal  resolve_name(char *name);
	static EVal  binary(OpKind op, const EVal &a, const EVal &b);
	static EVal  unary(OpKind op, const EVal &a);
	static EVal  literal(int type);
	static EVal  string_expr(const PartsVal &p);
	static EVal  field_expr(const EVal &obj, char *name);
	static EVal  index_expr(const EVal &obj, const EVal &idx);
	static EVal  slice_expr(const EVal &obj, const EVal &from, const EVal &to);
	static EVal  list_start(const EVal &e);
	static EVal  list_add(const EVal &elems, const EVal &e);
	static EVal  list_literal(const EVal &elems);
	static bool  use_value(const EVal &v);
	static bool  check_unused(const EVal &v);
	static bool  check_cond(const EVal &v, const char *what);
	static Stmt *expr_stmt(const EVal &v);
	static Stmt *assign_to(const EVal &target, const EVal &src);
	static Stmt *compound_to(const EVal &target, OpKind op, const EVal &src);
	static Stmt *step_to(const EVal &target, OpKind op);
	static Stmt *capture_to(const EVal &target, const PartsVal &p);
	static Stmt *capture_decl(char *name, int type, const PartsVal &p);
	static Stmt *make_command(StmtKind kind, const PartsVal &p, const char *op);
	static bool  check_interp(const EVal &v);
	static Stmt *make_read(const EVal &target, int mode, Expr *count);
	static Expr *read_count(char *name, int *mode);   // NULL for `all` (mode set to READ_ALL) or on error (mode -1)

	static int   struct_type(char *name);
	static int   list_of(int elem);
	static void  add_field(char *name, int type);
	static bool  define_struct(char *name);
	static bool  begin_init(int type);
	static bool  add_init(char *name, const EVal &v);
	static Stmt *end_init(char *name, int type);

	static EVal  if_value(const EVal &cond, const EVal &then_v, const EVal *else_v);
	static bool  begin_match(const EVal &subject);
	static bool  match_pattern(bool wildcard, const Value &v, const std::string &key);
	static void  match_arm(const EVal &v);
	static EVal  end_match(void);

	static void  push_scope(void);
	static void  pop_scope(void);
	static void  begin_for(void);
	static void  end_for(void);
	static bool  check_loop(const char *what);
	static Stmt *make_for(Stmt *init, Expr *cond, Stmt *post, const EVal &body);

	static Stmt *make_return(const EVal *src);
	static void  begin_call(void);
	static bool  add_arg(const EVal &v);
	static EVal  end_call(char *name);
	static EVal  end_module_call(const EVal &obj, char *name);
	static bool  add_import(char *path);
	static bool  load_pending_import(void);
	static bool  check_entry_point(void);

	static void  add_param(char *name, int type);
	static bool  begin_function(const char *name, int ret /* -1 = no return type */);
	static bool  end_function(const EVal &body);
	static void  reset_scopes(void);
}

%union {
	char *sval;
	int ival;
	int32_t i32val;
	int64_t i64val;
	unsigned int uival;
	uint32_t ui32val;
	uint64_t ui64val;
	double fval;
	bool bval;
	char byval;
	EVal ev;
	PartsVal pv;
	Stmt *stmt;
	Expr *node;
}

%destructor { free($$); } <sval>

%token T_STRING T_INT T_INT32 T_INT64 T_UINT T_UINT32 T_UINT64 T_FLOAT T_BOOL T_BYTE

%token T_FUNC T_RETURN T_STRUCT
%token T_IF T_ELSE T_MATCH T_FOR T_BREAK T_CONTINUE T_IMPORT T_CONST

%token ASSIGN LPAREN RPAREN LBRACE RBRACE LBRACKET RBRACKET COMMA DOT COLON SEMI ARROW UNDERSCORE
%token NEWLINE

%token PLUS MINUS STAR SLASH PERCENT
%token SHL SHR BAND BOR BXOR
%token EQ NE LT LE GT GE
%token AND OR NOT
%token PLUS_ASSIGN MINUS_ASSIGN STAR_ASSIGN SLASH_ASSIGN PERCENT_ASSIGN
%token INC DEC

// <~ run, <~= run and capture, <~& run in the background, ~> read stdin.
// "text ${name} text" and `<~ text ${name} text` arrive as STR_START / CMD_...,
// then TEXT and INTERP_START path INTERP_END pieces
%token CMD_RUN CMD_CAPTURE CMD_BG READ
%token STR_START STR_END INTERP_START INTERP_END
%token <sval> TEXT

%token <ui64val> V_INT
%token <fval> V_FLOAT
%token <bval> V_BOOL
%token <sval> ID

%type <ival> typespec rettype
%type <stmt> stmt declaration const_decl struct_decl assignment return_stmt command read_stmt
%type <stmt> for_stmt for_rest opt_simple opt_post
%type <node> items for_cond opt_cond
%type <ev> expr value call block block_items arm_value if_head if_expr match_expr
%type <ev> interp_path opt_index list_elems
%type <pv> parts
%type <sval> import_text

%start unit

%nonassoc LOWEST                          // only for the empty list literal [] (see expr)
%left OR                                  // 7 (lowest)
%left AND                                 // 6
%left EQ NE LT LE GT GE                   // 5
%left PLUS MINUS BOR BXOR                 // 4
%left STAR SLASH PERCENT SHL SHR BAND     // 3
%right NOT UNARY                          // 2  unary ! - +
%left DOT LBRACKET                        // 1 (highest)  member access, indexing

%%

unit:
    program {
        if (!check_entry_point()) YYERROR;
    }
    ;

program:
    { reset_scopes(); }
    | program toplevel end {
        // an import is read here, right after its line, so the lexer
        // continues with the imported file before the rest of this one
        if (!load_pending_import()) YYERROR;
    }
    ;

// a statement ends at a newline or ';'
end:
    NEWLINE
    | SEMI
    ;

// code only runs from main(), so the top level holds just declarations:
// import, const, struct and func.
// Other statements are parsed here only to give a clear error.
toplevel:
    import_decl { }
    | struct_def { }
    | function { }
    | stmt {
        if ($1->kind != S_CONST) {
            fprintf(stderr, "error: code cannot run at the top level; only import, const, struct and func are allowed there (code runs from 'main')\n");
            YYERROR;
        }
        wham_add_global($1);
    }
    | value {
        fprintf(stderr, "error: code cannot run at the top level; only import, const, struct and func are allowed there (code runs from 'main')\n");
        YYERROR;
    }
    ;

// import "drip.wham"   (its functions are then called as drip.name(...))
import_decl:
    T_IMPORT STR_START import_text STR_END {
        if (!add_import($3)) YYERROR;
    }
    ;

import_text:
    TEXT { $$ = $1; }
    | import_text TEXT {
        size_t n = strlen($1);
        $$ = (char *)realloc($1, n + strlen($2) + 1);
        strcpy($$ + n, $2);
        free($2);
    }
    ;

function:
    T_FUNC ID LPAREN params RPAREN rettype {
        if (!begin_function($2, $6)) YYERROR;
    }
    LBRACE block_items RBRACE {
        free($2);
        if (!end_function($9)) YYERROR;
    }
    ;

params:
    | param_list { }
    ;

param_list:
    param { }
    | param_list COMMA param { }
    ;

param:
    typespec ID { add_param($2, $1); }
    ;

rettype:
    { $$ = -1; }
    | typespec { $$ = $1; }
    ;

/* ---- blocks ---- */

// { ... } with its own scope. Its value is the value on its last line, if there
// is one (used by if/match as values): `if c { "a" } else { "b" }`
block:
    LBRACE { push_scope(); } block_items RBRACE {
        pop_scope();
        $$ = $3;
    }
    ;

// statements separated by newlines or ';'; the last one needs no terminator.
// The node is an E_BLOCK; type/kind describe the value on the last line.
block_items:
    items {
        $$ = no_value();
        $$.node = $1;
    }
    | items stmt {
        $1->stmts.push_back($2);
        $$ = no_value();
        $$.node = $1;
    }
    | items value {
        $1->tail = $2.node;
        $1->type = $2.type;
        $$ = $2;
        $$.node = $1;
    }
    ;

items:
    { $$ = new_expr(E_BLOCK, WT_VOID); }
    | items stmt end {
        $1->stmts.push_back($2);
        $$ = $1;
    }
    | items value end {
        if (!check_unused($2)) YYERROR;
        $1->stmts.push_back(expr_stmt($2));
        $$ = $1;
    }
    ;

// statements that are not values
stmt:
    declaration { $$ = $1; }
    | const_decl { $$ = $1; }
    | struct_decl { $$ = $1; }
    | assignment { $$ = $1; }
    | return_stmt { $$ = $1; }
    | command { $$ = $1; }
    | read_stmt { $$ = $1; }
    | for_stmt { $$ = $1; }
    | T_BREAK {
        if (!check_loop("break")) YYERROR;
        $$ = new_stmt(S_BREAK);
    }
    | T_CONTINUE {
        if (!check_loop("continue")) YYERROR;
        $$ = new_stmt(S_CONTINUE);
    }
    ;

/* ---- declarations and assignments ---- */

declaration:
    typespec ID {
        $$ = declare_var($2, $1, NULL);
        if (!$$) YYERROR;
    }
    | typespec ID ASSIGN value {
        $$ = declare_var($2, $1, &$4);
        if (!$$) YYERROR;
    }
    // cmdResponse result <~= echo hi
    | typespec ID CMD_CAPTURE parts {
        $$ = capture_decl($2, $1, $4);
        if (!$$) YYERROR;
    }
    ;

// const string NAME = "Oskaras"
const_decl:
    T_CONST typespec ID ASSIGN value {
        $$ = declare_const($3, $2, $5);
        if (!$$) YYERROR;
    }
    ;

assignment:
    expr ASSIGN value            { $$ = assign_to($1, $3);             if (!$$) YYERROR; }
    | expr PLUS_ASSIGN expr      { $$ = compound_to($1, OP_ADD, $3);   if (!$$) YYERROR; }
    | expr MINUS_ASSIGN expr     { $$ = compound_to($1, OP_SUB, $3);   if (!$$) YYERROR; }
    | expr STAR_ASSIGN expr      { $$ = compound_to($1, OP_MUL, $3);   if (!$$) YYERROR; }
    | expr SLASH_ASSIGN expr     { $$ = compound_to($1, OP_DIV, $3);   if (!$$) YYERROR; }
    | expr PERCENT_ASSIGN expr   { $$ = compound_to($1, OP_MOD, $3);   if (!$$) YYERROR; }
    | expr INC                   { $$ = step_to($1, OP_ADD);           if (!$$) YYERROR; }
    | expr DEC                   { $$ = step_to($1, OP_SUB);           if (!$$) YYERROR; }
    | expr CMD_CAPTURE parts     { $$ = capture_to($1, $3);            if (!$$) YYERROR; }
    ;

return_stmt:
    T_RETURN       { $$ = make_return(NULL); if (!$$) YYERROR; }
    | T_RETURN value { $$ = make_return(&$2); if (!$$) YYERROR; }
    ;

/* ---- commands and input ---- */

// <~ echo ${x} done     runs the line in the shell
// <~& sleep 10          runs it in the background
command:
    CMD_RUN parts { $$ = make_command(S_CMD, $2, "<~");     if (!$$) YYERROR; }
    | CMD_BG parts { $$ = make_command(S_CMD_BG, $2, "<~&"); if (!$$) YYERROR; }
    ;

// ~> line        read one line
// ~> 5 : chunk   read 5 bytes
// ~> all : text  read everything
read_stmt:
    READ expr {
        $$ = make_read($2, READ_LINE, NULL);
        if (!$$) YYERROR;
    }
    | READ V_INT COLON expr {
        if ($2 == 0) {
            fprintf(stderr, "error: '~>' needs a byte count above 0\n");
            YYERROR;
        }
        EVal n = literal(WT_LIT_INT);
        n.node->lit.u = $2;
        $$ = make_read($4, READ_BYTES, n.node);
        if (!$$) YYERROR;
    }
    | READ ID COLON expr {
        int mode;
        Expr *count = read_count($2, &mode);
        if (mode < 0) YYERROR;
        $$ = make_read($4, mode, count);
        if (!$$) YYERROR;
    }
    ;

// the inside of a string literal or a command
parts:
    {
        $$.pieces = 0;
        $$.interps = 0;
        $$.list = new std::vector<Part>();
    }
    | parts TEXT {
        Part p;
        p.text = $2;
        free($2);
        $$ = $1;
        $$.list->push_back(p);
        $$.pieces++;
    }
    | parts INTERP_START interp_path INTERP_END {
        if (!check_interp($3)) YYERROR;
        Part p;
        p.expr = $3.node;
        $$ = $1;
        $$.list->push_back(p);
        $$.pieces++;
        $$.interps++;
    }
    ;

// what can go inside ${ }: a variable or a field of one (x, p.x, a.b.c)
interp_path:
    ID {
        $$ = resolve_name($1);
        if ($$.type < 0) YYERROR;
    }
    | interp_path DOT ID {
        $$ = field_expr($1, $3);
        if ($$.type < 0) YYERROR;
    }
    ;

/* ---- structs ---- */

// struct point { int x, int y }
struct_def:
    T_STRUCT ID LBRACE fields RBRACE {
        if (!define_struct($2)) YYERROR;
    }
    ;

fields:
    | field_list { }
    | field_list end { }
    | field_list COMMA { }
    ;

field_list:
    field { }
    | field_list COMMA field { }
    ;

field:
    typespec ID { add_field($2, $1); }
    ;

// point p { x: 3  y: 5 }   (one `name: value` per line, or separated by ';')
struct_decl:
    typespec ID LBRACE {
        if (!check_not_top_level($2) || !begin_init($1)) YYERROR;
    } init_block RBRACE {
        $$ = end_init($2, $1);
        if (!$$) YYERROR;
    }
    ;

init_block:
    init_items { }
    | init_items init { }
    ;

init_items:
    | init_items init end { }
    ;

init:
    ID COLON value {
        if (!add_init($1, $3)) YYERROR;
    }
    ;

/* ---- if / match / for ---- */

// values: if, match and plain expressions
value:
    expr { $$ = $1; }
    | if_expr { $$ = $1; }
    | match_expr { $$ = $1; }
    ;

if_head:
    T_IF expr {
        if (!check_cond($2, "if")) YYERROR;
        $$ = $2;
    }
    ;

// as a value, `else` is required and every branch must end with a value of one type
if_expr:
    if_head block { $$ = if_value($1, $2, NULL); }
    | if_head block T_ELSE block { $$ = if_value($1, $2, &$4); }
    | if_head block T_ELSE if_expr { $$ = if_value($1, $2, &$4); }
    ;

// match test {
//     5 => "five"
//     0 => { string t = "zero"; t }
//     _ => "other"
// }
match_expr:
    T_MATCH expr LBRACE {
        if (!begin_match($2)) YYERROR;
    } arm_block RBRACE {
        $$ = end_match();
        if ($$.type < 0) YYERROR;
    }
    ;

arm_block:
    arm_items { }
    | arm_items arm { }
    ;

arm_items:
    | arm_items arm end { }
    ;

arm:
    pattern ARROW arm_value { match_arm($3); }
    ;

pattern:
    UNDERSCORE {
        if (!match_pattern(true, Value(), "_")) YYERROR;
    }
    | V_INT {
        Value v; v.type = WT_LIT_INT; v.u = $1;
        if (!match_pattern(false, v, std::to_string($1))) YYERROR;
    }
    | MINUS V_INT {
        Value v; v.type = WT_LIT_INT; v.u = (uint64_t)0 - $2;
        if (!match_pattern(false, v, "-" + std::to_string($2))) YYERROR;
    }
    | V_FLOAT {
        Value v; v.type = WT_LIT_FLOAT; v.f = $1;
        if (!match_pattern(false, v, std::to_string($1))) YYERROR;
    }
    | MINUS V_FLOAT {
        Value v; v.type = WT_LIT_FLOAT; v.f = -$2;
        if (!match_pattern(false, v, std::to_string(-$2))) YYERROR;
    }
    | V_BOOL {
        Value v; v.type = WT_BOOL; v.u = $1 ? 1 : 0;
        if (!match_pattern(false, v, $1 ? "true" : "false")) YYERROR;
    }
    | STR_START parts STR_END {
        Value v; v.type = WT_STRING;
        for (const Part &p : *$2.list) v.s += p.text;
        bool fixed = $2.interps == 0;
        delete $2.list;
        if (!fixed) {
            fprintf(stderr, "error: a match pattern must be a fixed value; it cannot contain ${...}\n");
            YYERROR;
        }
        if (!match_pattern(false, v, "\"" + v.s + "\"")) YYERROR;
    }
    ;

arm_value:
    value { $$ = $1; }
    | block { $$ = $1; }
    ;

// for int i = 0; i < 5; i++ { }    for cond { }    for { }
for_stmt:
    for_start for_rest {
        end_for();
        $$ = $2;
    }
    ;

for_start:
    T_FOR { begin_for(); }
    ;

for_rest:
    block { $$ = make_for(NULL, NULL, NULL, $1); }
    | for_cond block { $$ = make_for(NULL, $1, NULL, $2); }
    | opt_simple SEMI opt_cond SEMI opt_post block { $$ = make_for($1, $3, $5, $6); }
    ;

for_cond:
    expr {
        if (!check_cond($1, "for")) YYERROR;
        $$ = $1.node;
    }
    ;

opt_simple:
    { $$ = NULL; }
    | declaration { $$ = $1; }
    | assignment { $$ = $1; }
    | expr {
        if (!check_unused($1)) YYERROR;
        $$ = expr_stmt($1);
    }
    ;

opt_cond:
    { $$ = NULL; }
    | expr {
        if (!check_cond($1, "for")) YYERROR;
        $$ = $1.node;
    }
    ;

opt_post:
    { $$ = NULL; }
    | assignment { $$ = $1; }
    | expr {
        if (!check_unused($1)) YYERROR;
        $$ = expr_stmt($1);
    }
    ;

/* ---- calls ---- */

call:
    ID LPAREN { begin_call(); } args RPAREN {
        $$ = end_call($1);
        if ($$.type < 0) YYERROR;
    }
    ;

args:
    | arg_list { }
    ;

arg_list:
    value { if (!add_arg($1)) YYERROR; }
    | arg_list COMMA value { if (!add_arg($3)) YYERROR; }
    ;

/* ---- expressions ---- */

expr:
    expr PLUS expr      { $$ = binary(OP_ADD, $1, $3);  if ($$.type < 0) YYERROR; }
    | expr MINUS expr   { $$ = binary(OP_SUB, $1, $3);  if ($$.type < 0) YYERROR; }
    | expr STAR expr    { $$ = binary(OP_MUL, $1, $3);  if ($$.type < 0) YYERROR; }
    | expr SLASH expr   { $$ = binary(OP_DIV, $1, $3);  if ($$.type < 0) YYERROR; }
    | expr PERCENT expr { $$ = binary(OP_MOD, $1, $3);  if ($$.type < 0) YYERROR; }
    | expr SHL expr     { $$ = binary(OP_SHL, $1, $3);  if ($$.type < 0) YYERROR; }
    | expr SHR expr     { $$ = binary(OP_SHR, $1, $3);  if ($$.type < 0) YYERROR; }
    | expr BAND expr    { $$ = binary(OP_BAND, $1, $3); if ($$.type < 0) YYERROR; }
    | expr BOR expr     { $$ = binary(OP_BOR, $1, $3);  if ($$.type < 0) YYERROR; }
    | expr BXOR expr    { $$ = binary(OP_BXOR, $1, $3); if ($$.type < 0) YYERROR; }
    | expr EQ expr      { $$ = binary(OP_EQ, $1, $3);   if ($$.type < 0) YYERROR; }
    | expr NE expr      { $$ = binary(OP_NE, $1, $3);   if ($$.type < 0) YYERROR; }
    | expr LT expr      { $$ = binary(OP_LT, $1, $3);   if ($$.type < 0) YYERROR; }
    | expr LE expr      { $$ = binary(OP_LE, $1, $3);   if ($$.type < 0) YYERROR; }
    | expr GT expr      { $$ = binary(OP_GT, $1, $3);   if ($$.type < 0) YYERROR; }
    | expr GE expr      { $$ = binary(OP_GE, $1, $3);   if ($$.type < 0) YYERROR; }
    | expr AND expr     { $$ = binary(OP_AND, $1, $3);  if ($$.type < 0) YYERROR; }
    | expr OR expr      { $$ = binary(OP_OR, $1, $3);   if ($$.type < 0) YYERROR; }
    | NOT expr   %prec UNARY { $$ = unary(OP_NOT, $2); if ($$.type < 0) YYERROR; }
    | MINUS expr %prec UNARY { $$ = unary(OP_NEG, $2); if ($$.type < 0) YYERROR; }
    | PLUS expr  %prec UNARY { $$ = unary(OP_POS, $2); if ($$.type < 0) YYERROR; }
    | LPAREN value RPAREN {
        if (!use_value($2)) YYERROR;
        $$ = ev($2.type, K_VALUE, $2.node);
    }
    // field access, or a constant from an imported module
    | expr DOT ID {
        $$ = field_expr($1, $3);
        if ($$.type < 0) YYERROR;
    }
    // drip.check("x"): a function from an imported module
    | expr DOT ID LPAREN { begin_call(); } args RPAREN {
        $$ = end_module_call($1, $3);
        if ($$.type < 0) YYERROR;
    }
    | expr LBRACKET expr RBRACKET {
        $$ = index_expr($1, $3);
        if ($$.type < 0) YYERROR;
    }
    | expr LBRACKET opt_index COLON opt_index RBRACKET {
        $$ = slice_expr($1, $3, $5);
        if ($$.type < 0) YYERROR;
    }
    | call { $$ = $1; }
    | LBRACKET RBRACKET %prec LOWEST {
        $$ = ev(WT_EMPTY_LIST, K_VALUE, new_expr(E_LIST, WT_EMPTY_LIST));
    }
    | LBRACKET list_elems RBRACKET {
        $$ = list_literal($2);
        if ($$.type < 0) YYERROR;
    }
    | LBRACKET list_elems COMMA RBRACKET {
        $$ = list_literal($2);
        if ($$.type < 0) YYERROR;
    }
    | V_INT {
        $$ = literal(WT_LIT_INT);
        $$.node->lit.u = $1;
    }
    | V_FLOAT {
        $$ = literal(WT_LIT_FLOAT);
        $$.node->lit.f = $1;
    }
    | V_BOOL {
        $$ = literal(WT_BOOL);
        $$.node->lit.u = $1 ? 1 : 0;
    }
    | STR_START parts STR_END { $$ = string_expr($2); }
    | ID {
        $$ = resolve_name($1);
        if ($$.type < 0) YYERROR;
    }
    ;

opt_index:
    { $$ = ev(-2, K_NONE); }
    | expr { $$ = $1; }
    ;

// elements of [a, b, c]: an E_LIST node whose type is the elements' common type
list_elems:
    expr {
        $$ = list_start($1);
        if ($$.type < 0) YYERROR;
    }
    | list_elems COMMA expr {
        $$ = list_add($1, $3);
        if ($$.type < 0) YYERROR;
    }
    ;

typespec:
    T_STRING { $$ = WT_STRING; }
    | T_INT { $$ = WT_INT; }
    | T_INT32 { $$ = WT_INT32; }
    | T_INT64 { $$ = WT_INT64; }
    | T_UINT { $$ = WT_UINT; }
    | T_UINT32 { $$ = WT_UINT32; }
    | T_UINT64 { $$ = WT_UINT64; }
    | T_FLOAT { $$ = WT_FLOAT; }
    | T_BOOL { $$ = WT_BOOL; }
    | T_BYTE { $$ = WT_BYTE; }
    | LBRACKET RBRACKET typespec { $$ = list_of($3); }
    | ID {
        $$ = struct_type($1);
        if ($$ < 0) YYERROR;
    }
    ;

%%

void yyerror(const char *s) {
	fprintf(stderr, "error: %s\n", s);
	exit(-1);
}

/* ---- symbol table ---- */

struct VarInfo {
	int type;
	bool cnst;
};
typedef std::unordered_map<std::string, VarInfo> Scope;

struct FuncSig {
	int ret;                        // int, or -1 for no return type
	std::vector<int> params;
};

// scopes[0] holds the constants of every file; names from an imported file
// are stored as "module.NAME", functions likewise as "module.func"
static std::vector<Scope> scopes(1);
static std::unordered_map<std::string, FuncSig> functions;
static std::set<std::string> modules;                      // imported modules
static std::vector<std::string> module_stack;              // modules being read (imports nest)
static std::string pending_import;                         // import to read after its line
static std::vector<std::pair<std::string, int> > pending_params;
static std::vector<std::vector<Expr *> > call_args;        // arguments of the calls being parsed (calls nest)
static int current_ret = -2;                               // -2 = not inside a function, -1 = function without return type
static Function *current_function = NULL;
static int loop_depth = 0;                                 // for loops around the current statement

// structs: a struct's type is WT_STRUCT_BASE + its index in struct_defs
struct StructDef {
	std::string name;
	std::vector<std::pair<std::string, int> > fields;   // name, type
};
static std::deque<StructDef> struct_defs;              // deque: references stay valid as it grows
static std::unordered_map<std::string, int> struct_ids;
static std::vector<std::pair<std::string, int> > pending_fields;

// `point p { ... }` being filled (a stack: an if inside a field value may hold another)
struct InitFrame {
	int type;
	std::vector<std::string> seen;   // fields already set
	std::vector<FieldInit> values;
};
static std::vector<InitFrame> inits;

// lists: a list type is WT_LIST_BASE + its index; list_elems_of holds the element type
static std::vector<int> list_elems_of;
static std::deque<std::string> list_names;

// match expressions being parsed (they nest)
struct MatchFrame {
	Expr *node;
	int subject;
	bool wildcard = false;
	std::set<std::string> seen;      // patterns used so far
	MatchArm pending;                // pattern of the arm being parsed
	bool any_arm = false;
	bool no_value = false;           // an arm without a value
	bool mixed = false;              // arms of different types
	int type = -1;                   // common type of the arm values
};
static std::vector<MatchFrame> matches;

// text for messages; a deque keeps the c_str() pointers valid
static std::deque<std::string> text_pool;
static const char *intern(const std::string &s) {
	text_pool.push_back(s);
	return text_pool.back().c_str();
}

static void add_builtins(void);

void wham_reset_symbols(void) {
	scopes.clear();
	scopes.resize(1);
	functions.clear();
	modules.clear();
	module_stack.clear();
	pending_import.clear();
	pending_params.clear();
	call_args.clear();
	struct_defs.clear();
	struct_ids.clear();
	pending_fields.clear();
	inits.clear();
	list_elems_of.clear();
	list_names.clear();
	matches.clear();
	text_pool.clear();
	current_ret = -2;
	current_function = NULL;
	loop_depth = 0;
	wham_reset_program();
}

// called at the start of every parse: drop any state left by an aborted parse
static void reset_scopes(void) {
	scopes.resize(1);
	module_stack.clear();
	pending_import.clear();
	pending_params.clear();
	call_args.clear();
	pending_fields.clear();
	inits.clear();
	matches.clear();
	current_ret = -2;
	current_function = NULL;
	loop_depth = 0;
	add_builtins();
}

// the name a top-level declaration gets: prefixed inside an imported file
static std::string global_name(const std::string &name) {
	return module_stack.empty() ? name : module_stack.back() + "." + name;
}

/* ---- types ---- */

static int list_elem(int t) { return list_elems_of[t - WT_LIST_BASE]; }

int wham_list_elem(int t) { return list_elem(t); }

const std::vector<std::pair<std::string, int> > &wham_struct_fields(int stype) {
	return struct_defs[stype - WT_STRUCT_BASE].fields;
}

int wham_cmd_response_type(void) {
	return struct_ids["cmdResponse"];
}

static const char *type_name(int t) {
	if (t >= WT_LIST_BASE && t - WT_LIST_BASE < (int)list_names.size())
		return list_names[t - WT_LIST_BASE].c_str();
	if (is_struct(t) && t - WT_STRUCT_BASE < (int)struct_defs.size())
		return struct_defs[t - WT_STRUCT_BASE].name.c_str();
	switch (t) {
		case WT_STRING:     return "string";
		case WT_INT:        return "int";
		case WT_INT32:      return "int32";
		case WT_INT64:      return "int64";
		case WT_UINT:       return "uint";
		case WT_UINT32:     return "uint32";
		case WT_UINT64:     return "uint64";
		case WT_FLOAT:      return "float";
		case WT_BOOL:       return "bool";
		case WT_BYTE:       return "byte";
		case WT_LIT_INT:    return "int";
		case WT_LIT_FLOAT:  return "float";
		case WT_VOID:       return "void";
		case WT_MIXED:      return "mixed";
		case WT_MODULE:     return "module";
		case WT_EMPTY_LIST: return "[]";
	}
	return "?";
}

static const char *op_name(OpKind op) {
	switch (op) {
		case OP_ADD: return "+";   case OP_SUB: return "-";   case OP_MUL: return "*";
		case OP_DIV: return "/";   case OP_MOD: return "%";
		case OP_SHL: return "<<";  case OP_SHR: return ">>";
		case OP_BAND: return "&";  case OP_BOR: return "|";   case OP_BXOR: return "^";
		case OP_EQ: return "==";   case OP_NE: return "!=";
		case OP_LT: return "<";    case OP_LE: return "<=";   case OP_GT: return ">";  case OP_GE: return ">=";
		case OP_AND: return "&&";  case OP_OR: return "||";
		case OP_NOT: return "!";   case OP_NEG: return "-";   case OP_POS: return "+";
	}
	return "?";
}

// []T: list types are created on first use
static int list_of(int elem) {
	for (size_t i = 0; i < list_elems_of.size(); i++)
		if (list_elems_of[i] == elem) return WT_LIST_BASE + (int)i;
	list_elems_of.push_back(elem);
	list_names.push_back(std::string("[]") + type_name(elem));
	return WT_LIST_BASE + (int)list_elems_of.size() - 1;
}

// can a value of type `src` be stored in something of type `target`?
static bool compatible(int target, int src) {
	if (src == WT_LIT_INT)     return is_numeric(target);    // ints, uints, byte, float
	if (src == WT_LIT_FLOAT)   return target == WT_FLOAT;
	if (src == WT_EMPTY_LIST)  return is_list(target);
	if (target >= WT_LIST_BASE && src >= WT_LIST_BASE)       // [1, 2] fits []byte
		return compatible(list_elem(target), list_elem(src));
	return target == src;                                    // otherwise the types must match exactly
}

static bool check_assign(const std::string &name, int target, int src) {
	if (compatible(target, src)) return true;
	fprintf(stderr, "type error: cannot assign %s value to '%s' (type %s)\n",
	        type_name(src), name.c_str(), type_name(target));
	return false;
}

// the type two operands meet at, or -1 if they can't be combined.
// the same type meets itself; number literals adapt to the other side.
static int common_type(int a, int b) {
	if (a == b) return a;
	if (a == WT_EMPTY_LIST && is_list(b)) return b;
	if (b == WT_EMPTY_LIST && is_list(a)) return a;
	if (a >= WT_LIST_BASE && b >= WT_LIST_BASE) {
		int c = common_type(list_elem(a), list_elem(b));
		return c < 0 ? -1 : list_of(c);
	}
	if (!is_numeric(a) || !is_numeric(b)) return -1;
	if (a == WT_LIT_INT)   return (b == WT_LIT_FLOAT) ? WT_LIT_FLOAT : b;
	if (b == WT_LIT_INT)   return a;
	if (a == WT_LIT_FLOAT && b == WT_FLOAT) return WT_FLOAT;
	if (b == WT_LIT_FLOAT && a == WT_FLOAT) return WT_FLOAT;
	return -1;
}

// a value that is about to be used: it must actually be a value
static bool use_value(const EVal &v) {
	switch (v.type) {
		case WT_VOID:
			if (v.kind == K_CALL)
				fprintf(stderr, "error: a function with no return type cannot be used as a value\n");
			else if (v.kind == K_IF)
				fprintf(stderr, "error: an 'if' used as a value needs an 'else', and every branch must end with a value\n");
			else if (v.kind == K_MATCH)
				fprintf(stderr, "error: every arm of a 'match' used as a value must give a value\n");
			else
				fprintf(stderr, "error: this has no value\n");
			return false;
		case WT_MIXED:
			fprintf(stderr, "type error: the branches of this %s give values of different types\n",
			        v.kind == K_MATCH ? "'match'" : "'if'");
			return false;
		case WT_MODULE:
			fprintf(stderr, "error: a module cannot be used as a value; use module.name\n");
			return false;
	}
	return true;
}

// a value on a line of its own: only calls, if and match make sense there
static bool check_unused(const EVal &v) {
	if (v.kind == K_CALL || v.kind == K_IF || v.kind == K_MATCH) return true;
	fprintf(stderr, "error: this value is not used (only calls, if and match can stand on their own line)\n");
	return false;
}

static Stmt *expr_stmt(const EVal &v) {
	Stmt *s = new_stmt(S_EXPR);
	s->expr = v.node;
	return s;
}

static bool check_cond(const EVal &v, const char *what) {
	if (!use_value(v)) return false;
	if (v.type == WT_BOOL) return true;
	fprintf(stderr, "type error: the condition of '%s' must be bool, got %s\n", what, type_name(v.type));
	return false;
}

static int op_error(const char *op, int a, int b, const char *why) {
	fprintf(stderr, "type error: operator '%s' %s (got %s and %s)\n",
	        op, why, type_name(a), type_name(b));
	return -1;
}

// + - * / %   (+ also joins two strings)
static int arith_type(const char *op, int a, int b) {
	if (!strcmp(op, "+") && a == WT_STRING && b == WT_STRING) return WT_STRING;
	if (!is_numeric(a) || !is_numeric(b))
		return op_error(op, a, b, !strcmp(op, "+") ? "needs two numbers or two strings"
		                                          : "needs numeric operands");
	int c = common_type(a, b);
	if (c < 0) return op_error(op, a, b, "cannot mix these types");
	return c;
}

// & | ^   (integers of the same type)
static int bit_type(const char *op, int a, int b) {
	if (!is_integer(a) || !is_integer(b)) return op_error(op, a, b, "needs integer operands");
	int c = common_type(a, b);
	if (c < 0) return op_error(op, a, b, "cannot mix these types");
	return c;
}

// << >>   (integers; the result has the type of the left side)
static int shift_type(const char *op, int a, int b) {
	if (!is_integer(a) || !is_integer(b)) return op_error(op, a, b, "needs integer operands");
	return a;
}

// == != < <= > >=   (same-type values, result is bool)
static int cmp_type(const char *op, int a, int b) {
	int c = common_type(a, b);
	if (c < 0) return op_error(op, a, b, "compares values of the same type");
	bool ordering = (op[0] == '<' || op[0] == '>');
	if (ordering && !is_numeric(c) && c != WT_STRING)
		return op_error(op, a, b, "can only order numbers and strings");
	return WT_BOOL;
}

// && ||
static int logic_type(const char *op, int a, int b) {
	if (a != WT_BOOL || b != WT_BOOL) return op_error(op, a, b, "needs bool operands");
	return WT_BOOL;
}

static EVal binary(OpKind op, const EVal &a, const EVal &b) {
	if (!use_value(a) || !use_value(b)) return ERR;
	const char *s = op_name(op);
	int t, operand;
	switch (op) {
		case OP_SHL: case OP_SHR:
			t = operand = shift_type(s, a.type, b.type);     // the right side keeps its own type
			break;
		case OP_AND: case OP_OR:
			t = logic_type(s, a.type, b.type);
			operand = WT_BOOL;
			break;
		case OP_BAND: case OP_BOR: case OP_BXOR:
			t = operand = bit_type(s, a.type, b.type);
			break;
		case OP_EQ: case OP_NE: case OP_LT: case OP_LE: case OP_GT: case OP_GE:
			t = cmp_type(s, a.type, b.type);
			operand = common_type(a.type, b.type);
			break;
		default:
			t = operand = arith_type(s, a.type, b.type);
	}
	if (t < 0) return ERR;

	Expr *e = new_expr(E_BINARY, t);
	e->op = op;
	e->operand_type = operand;
	e->a = a.node;
	e->b = b.node;
	return ev(t, K_VALUE, e);
}

// ! - +
static EVal unary(OpKind op, const EVal &a) {
	if (!use_value(a)) return ERR;
	int t = a.type;
	bool ok;
	if (op == OP_NOT)      ok = (t == WT_BOOL);
	else if (op == OP_NEG) ok = is_numeric(t) && !is_unsigned(t);
	else                   ok = is_numeric(t);

	if (!ok) {
		fprintf(stderr, "type error: operator '%s' cannot be applied to %s\n", op_name(op), type_name(t));
		return ERR;
	}
	Expr *e = new_expr(E_UNARY, t);
	e->op = op;
	e->a = a.node;
	return ev(t, K_VALUE, e);
}

static EVal literal(int type) {
	Expr *e = new_expr(E_LIT, type);
	e->lit.type = type;
	return ev(type, K_VALUE, e);
}

// "text ${name} text"
static EVal string_expr(const PartsVal &p) {
	Expr *e = new_expr(E_STR, WT_STRING);
	e->parts = *p.list;
	delete p.list;
	return ev(WT_STRING, K_VALUE, e);
}

/* ---- variables ---- */

static void push_scope(void) { scopes.push_back(Scope()); }
static void pop_scope(void)  { if (scopes.size() > 1) scopes.pop_back(); }

static bool declare_in_scope(const std::string &name, int type, int init, bool cnst) {
	if (scopes.back().count(name)) {
		fprintf(stderr, "error: '%s' is already declared in this scope\n", name.c_str());
		return false;
	}
	if (init >= 0 && !check_assign(name, type, init))
		return false;

	VarInfo info;
	info.type = type;
	info.cnst = cnst;
	scopes.back()[name] = info;
	return true;
}

// variables live only inside functions (scopes[0] is the global scope)
static bool check_not_top_level(const char *name) {
	if (scopes.size() > 1) return true;
	fprintf(stderr, "error: variable '%s' cannot be declared at the top level; "
	                "only import, const, struct and func are allowed there\n", name);
	return false;
}

static Stmt *declare_var(char *cname, int type, const EVal *init) {
	std::string name(cname);
	free(cname);
	if (!check_not_top_level(name.c_str())) return NULL;
	if (init && !use_value(*init)) return NULL;
	if (!declare_in_scope(name, type, init ? init->type : -1, false)) return NULL;

	Stmt *s = new_stmt(S_DECL);
	s->name = name;
	s->type = type;
	s->expr = init ? init->node : NULL;
	return s;
}

// constants may be declared at the top level and inside functions
static Stmt *declare_const(char *cname, int type, const EVal &init) {
	std::string name(cname);
	free(cname);
	if (scopes.size() == 1) name = global_name(name);
	if (!use_value(init)) return NULL;
	if (!declare_in_scope(name, type, init.type, true)) return NULL;

	Stmt *s = new_stmt(S_CONST);
	s->name = name;
	s->type = type;
	s->expr = init.node;
	return s;
}

// a variable visible here: local scopes first, then this file's constants.
// `full` gets the name it is stored under.
static const VarInfo *find_var(const std::string &name, std::string *full) {
	for (size_t i = scopes.size(); i-- > 1; ) {
		auto found = scopes[i].find(name);
		if (found != scopes[i].end()) { *full = name; return &found->second; }
	}
	std::string g = global_name(name);
	auto found = scopes[0].find(g);
	if (found != scopes[0].end()) { *full = g; return &found->second; }
	return NULL;
}

static EVal var_value(const std::string &full, const VarInfo &v, const std::string &shown) {
	Expr *e = new_expr(E_VAR, v.type);
	e->name = full;
	EVal r = ev(v.type, K_VALUE, e);
	r.lv = !v.cnst;
	r.cnst = v.cnst;
	r.text = intern(shown);
	return r;
}

// a name used as a value: a variable or constant, or an imported module
static EVal resolve_name(char *cname) {
	std::string name(cname);
	free(cname);

	std::string full;
	const VarInfo *v = find_var(name, &full);
	if (v) return var_value(full, *v, name);
	if (modules.count(name)) {
		EVal m = ev(WT_MODULE);
		m.text = intern(name);
		return m;
	}
	if (functions.count(global_name(name)))
		fprintf(stderr, "error: '%s' is a function; call it with %s(...)\n", name.c_str(), name.c_str());
	else
		fprintf(stderr, "error: variable '%s' is not declared\n", name.c_str());
	return ERR;
}

// ---- assignment ----

static bool check_target(const EVal &t) {
	if (t.lv) return true;
	if (t.cnst)
		fprintf(stderr, "error: cannot assign to '%s': it is a constant\n", t.text ? t.text : "this value");
	else
		fprintf(stderr, "error: cannot assign to this expression (only variables, fields and list elements can be assigned)\n");
	return false;
}

static Stmt *assign_to(const EVal &target, const EVal &src) {
	if (!check_target(target) || !use_value(src)) return NULL;
	if (!check_assign(target.text ? target.text : "?", target.type, src.type)) return NULL;
	Stmt *s = new_stmt(S_ASSIGN);
	s->target = target.node;
	s->expr = src.node;
	return s;
}

// target += expr etc.: checked as `target + expr`, and the result must fit the target
static Stmt *compound_to(const EVal &target, OpKind op, const EVal &src) {
	if (!check_target(target) || !use_value(src)) return NULL;
	int result = arith_type(op_name(op), target.type, src.type);
	if (result < 0) return NULL;
	if (!check_assign(target.text ? target.text : "?", target.type, result)) return NULL;

	Stmt *s = new_stmt(S_COMPOUND);
	s->target = target.node;
	s->op = op;
	s->op_type = result;
	s->expr = src.node;
	return s;
}

// target++ / target--
static Stmt *step_to(const EVal &target, OpKind op) {
	if (!check_target(target)) return NULL;
	if (!is_integer(target.type)) {
		fprintf(stderr, "type error: operator '%s' needs an integer, but '%s' is %s\n",
		        op == OP_ADD ? "++" : "--", target.text ? target.text : "?", type_name(target.type));
		return NULL;
	}
	Stmt *s = new_stmt(S_STEP);
	s->target = target.node;
	s->op = op;
	return s;
}

/* ---- commands and input ---- */

static bool check_capture_type(int type) {
	if (type == wham_cmd_response_type()) return true;
	fprintf(stderr, "type error: '<~=' gives a cmdResponse, so the variable must be a cmdResponse, not %s\n",
	        type_name(type));
	return false;
}

static bool check_cmd(const PartsVal &p, const char *op) {
	if (p.pieces > 0) return true;
	fprintf(stderr, "error: '%s' needs a command after it\n", op);
	return false;
}

static Stmt *make_command(StmtKind kind, const PartsVal &p, const char *op) {
	Stmt *s = NULL;
	if (check_cmd(p, op)) {
		s = new_stmt(kind);
		s->parts = *p.list;
	}
	delete p.list;
	return s;
}

// result <~= cmd
static Stmt *capture_to(const EVal &target, const PartsVal &p) {
	if (!check_target(target) || !check_capture_type(target.type)) { delete p.list; return NULL; }
	Stmt *s = make_command(S_CAPTURE, p, "<~=");
	if (s) s->target = target.node;
	return s;
}

// cmdResponse result <~= cmd
static Stmt *capture_decl(char *cname, int type, const PartsVal &p) {
	if (!check_capture_type(type) || !check_cmd(p, "<~=")) { free(cname); delete p.list; return NULL; }
	Stmt *s = declare_var(cname, type, NULL);
	if (!s) { delete p.list; return NULL; }
	s->kind = S_CAPTURE;
	s->parts = *p.list;
	delete p.list;
	return s;
}

// ${name} in a string or command: the value is turned into text, so it must be
// a plain value (string, number, bool, byte)
static bool check_interp(const EVal &v) {
	if (!use_value(v)) return false;
	if (is_struct(v.type) || is_list(v.type)) {
		fprintf(stderr, "type error: cannot put a whole %s (%s) into a string or command; %s\n",
		        is_struct(v.type) ? "struct" : "list", type_name(v.type),
		        is_struct(v.type) ? "use one of its fields" : "use one of its elements");
		return false;
	}
	return true;
}

// ~> target: reads text, so the target must be a string variable
static Stmt *make_read(const EVal &target, int mode, Expr *count) {
	if (!check_target(target)) return NULL;
	if (target.type != WT_STRING) {
		fprintf(stderr, "type error: '~>' reads text, so '%s' must be a string, not %s\n",
		        target.text ? target.text : "?", type_name(target.type));
		return NULL;
	}
	Stmt *s = new_stmt(S_READ);
	s->target = target.node;
	s->read_mode = mode;
	s->expr = count;
	return s;
}

// the n of `~> n : target`: `all` or an integer variable
static Expr *read_count(char *cname, int *mode) {
	std::string name(cname);
	if (name == "all") {
		free(cname);
		*mode = READ_ALL;
		return NULL;
	}
	*mode = -1;
	std::string full;
	const VarInfo *v = find_var(name, &full);
	if (!v) {
		fprintf(stderr, "error: '~> %s : ...' needs a byte count or 'all'; '%s' is not declared\n",
		        name.c_str(), name.c_str());
		free(cname);
		return NULL;
	}
	if (!is_integer(v->type)) {
		fprintf(stderr, "type error: the byte count of '~>' must be an integer, but '%s' is %s\n",
		        name.c_str(), type_name(v->type));
		free(cname);
		return NULL;
	}
	EVal e = resolve_name(cname);
	*mode = READ_BYTES;
	return e.node;
}

/* ---- structs ---- */

// the type of `field` in struct type `stype` (and its index), or -1 (after printing an error)
static int field_lookup(int stype, const std::string &field, int *index) {
	if (!is_struct(stype) || stype - WT_STRUCT_BASE >= (int)struct_defs.size()) {
		fprintf(stderr, "type error: cannot access field '%s' of a value of type %s, which is not a struct\n",
		        field.c_str(), type_name(stype));
		return -1;
	}
	const StructDef &def = struct_defs[stype - WT_STRUCT_BASE];
	for (size_t i = 0; i < def.fields.size(); i++)
		if (def.fields[i].first == field) {
			*index = (int)i;
			return def.fields[i].second;
		}

	fprintf(stderr, "error: struct '%s' has no field '%s'\n", def.name.c_str(), field.c_str());
	return -1;
}

// expr.field, or module.NAME (a constant of an imported file)
static EVal field_expr(const EVal &obj, char *cname) {
	std::string field(cname);
	free(cname);

	if (obj.type == WT_MODULE) {
		std::string full = std::string(obj.text) + "." + field;
		auto found = scopes[0].find(full);
		if (found == scopes[0].end()) {
			fprintf(stderr, "error: module '%s' has no constant '%s'\n", obj.text, field.c_str());
			return ERR;
		}
		return var_value(full, found->second, full);
	}
	if (!use_value(obj)) return ERR;

	int idx;
	int t = field_lookup(obj.type, field, &idx);
	if (t < 0) return ERR;
	Expr *e = new_expr(E_FIELD, t);
	e->a = obj.node;
	e->field = idx;
	EVal r = ev(t, K_VALUE, e);
	r.lv = obj.lv;
	r.cnst = obj.cnst;
	r.text = obj.text ? intern(std::string(obj.text) + "." + field) : NULL;
	return r;
}

// a type written as a name: must be a struct that was defined earlier
static int struct_type(char *cname) {
	std::string name(cname);
	free(cname);

	auto it = struct_ids.find(name);
	if (it == struct_ids.end()) {
		fprintf(stderr, "error: unknown type '%s'\n", name.c_str());
		return -1;
	}
	return it->second;
}

static void add_field(char *cname, int type) {
	pending_fields.push_back(std::make_pair(std::string(cname), type));
	free(cname);
}

static void store_struct(const std::string &name) {
	StructDef def;
	def.name = name;
	def.fields = pending_fields;
	struct_defs.push_back(def);
	struct_ids[name] = WT_STRUCT_BASE + (int)struct_defs.size() - 1;
}

// built in: struct cmdResponse { int code, string stdout, string stderr }  (the result of <~=)
static void add_builtins(void) {
	if (struct_ids.count("cmdResponse")) return;
	pending_fields.clear();
	pending_fields.push_back(std::make_pair(std::string("code"), (int)WT_INT));
	pending_fields.push_back(std::make_pair(std::string("stdout"), (int)WT_STRING));
	pending_fields.push_back(std::make_pair(std::string("stderr"), (int)WT_STRING));
	store_struct("cmdResponse");
	pending_fields.clear();
}

// finishes `struct name { fields }`; the fields were collected by add_field
static bool define_struct(char *cname) {
	std::string name(cname);
	free(cname);

	bool ok = true;
	auto existing = struct_ids.find(name);
	if (existing != struct_ids.end()) {
		// writing out the built-in cmdResponse (as the PDF does) is allowed if it matches
		if (name == "cmdResponse" && struct_defs[existing->second - WT_STRUCT_BASE].fields == pending_fields) {
			pending_fields.clear();
			return true;
		}
		if (name == "cmdResponse")
			fprintf(stderr, "error: 'cmdResponse' is built in as { int code, string stdout, string stderr } and cannot be changed\n");
		else
			fprintf(stderr, "error: struct '%s' is already defined\n", name.c_str());
		ok = false;
	}
	for (size_t i = 0; ok && i < pending_fields.size(); i++)
		for (size_t j = i + 1; ok && j < pending_fields.size(); j++)
			if (pending_fields[i].first == pending_fields[j].first) {
				fprintf(stderr, "error: struct '%s' has two fields named '%s'\n",
				        name.c_str(), pending_fields[i].first.c_str());
				ok = false;
			}

	if (ok) store_struct(name);
	pending_fields.clear();
	return ok;
}

// `point p { x: 3 ... }`: start filling a struct of this type
static bool begin_init(int type) {
	if (!is_struct(type)) {
		fprintf(stderr, "error: only structs can be initialized with { }, not %s\n", type_name(type));
		return false;
	}
	InitFrame f;
	f.type = type;
	inits.push_back(f);
	return true;
}

// one `field: value` line
static bool add_init(char *cname, const EVal &v) {
	std::string field(cname);
	free(cname);

	InitFrame &f = inits.back();
	const StructDef &def = struct_defs[f.type - WT_STRUCT_BASE];
	for (size_t i = 0; i < f.seen.size(); i++)
		if (f.seen[i] == field) {
			fprintf(stderr, "error: field '%s' of '%s' is set twice\n", field.c_str(), def.name.c_str());
			return false;
		}
	int idx;
	int ftype = field_lookup(f.type, field, &idx);
	if (ftype < 0 || !use_value(v)) return false;
	if (!check_assign(def.name + "." + field, ftype, v.type)) return false;

	f.seen.push_back(field);
	FieldInit fi;
	fi.field = idx;
	fi.type = ftype;
	fi.value = v.node;
	f.values.push_back(fi);
	return true;
}

// the closing } of `point p { ... }`: declares p; fields not given are zero
static Stmt *end_init(char *cname, int type) {
	InitFrame f = inits.back();
	inits.pop_back();
	Stmt *s = declare_var(cname, type, NULL);
	if (!s) return NULL;
	s->kind = S_STRUCT_INIT;
	s->inits = f.values;
	return s;
}

/* ---- lists and strings ---- */

static bool check_index(const EVal &i, const char *what) {
	if (!use_value(i)) return false;
	if (is_integer(i.type)) return true;
	fprintf(stderr, "type error: %s must be an integer, got %s\n", what, type_name(i.type));
	return false;
}

// list[i] or string[i] (a byte)
static EVal index_expr(const EVal &obj, const EVal &idx) {
	if (!use_value(obj) || !check_index(idx, "an index")) return ERR;
	int t;
	if (obj.type == WT_STRING) t = WT_BYTE;
	else if (obj.type >= WT_LIST_BASE) t = list_elem(obj.type);
	else if (obj.type == WT_EMPTY_LIST) {
		fprintf(stderr, "error: cannot index the empty list []\n");
		return ERR;
	} else {
		fprintf(stderr, "type error: only lists and strings can be indexed with [ ], not %s\n", type_name(obj.type));
		return ERR;
	}
	Expr *e = new_expr(E_INDEX, t);
	e->a = obj.node;
	e->b = idx.node;
	EVal r = ev(t, K_VALUE, e);
	if (obj.type != WT_STRING) {   // strings cannot be changed, so their bytes are not assignable
		r.lv = obj.lv;
		r.cnst = obj.cnst;
		r.text = obj.text ? intern(std::string(obj.text) + "[...]") : NULL;
	}
	return r;
}

// list[a:b] or string[a:b]; a and b are optional
static EVal slice_expr(const EVal &obj, const EVal &from, const EVal &to) {
	if (!use_value(obj)) return ERR;
	if (from.kind != K_NONE && !check_index(from, "the start of a slice")) return ERR;
	if (to.kind != K_NONE && !check_index(to, "the end of a slice")) return ERR;
	if (obj.type != WT_STRING && !is_list(obj.type)) {
		fprintf(stderr, "type error: only lists and strings can be sliced with [a:b], not %s\n", type_name(obj.type));
		return ERR;
	}
	Expr *e = new_expr(E_SLICE, obj.type);
	e->a = obj.node;
	e->b = from.kind != K_NONE ? from.node : NULL;
	e->c = to.kind != K_NONE ? to.node : NULL;
	return ev(obj.type, K_VALUE, e);
}

static EVal list_start(const EVal &e) {
	if (!use_value(e)) return ERR;
	Expr *l = new_expr(E_LIST, e.type);
	l->args.push_back(e.node);
	return ev(e.type, K_VALUE, l);
}

static EVal list_add(const EVal &elems, const EVal &e) {
	if (!use_value(e)) return ERR;
	int c = common_type(elems.type, e.type);
	if (c < 0) {
		fprintf(stderr, "type error: all elements of a list must have the same type (got %s and %s)\n",
		        type_name(elems.type), type_name(e.type));
		return ERR;
	}
	elems.node->args.push_back(e.node);
	return ev(c, K_VALUE, elems.node);
}

static EVal list_literal(const EVal &elems) {
	int t = list_of(elems.type);
	elems.node->type = t;
	return ev(t, K_VALUE, elems.node);
}

/* ---- if / match / loops ---- */

// the value of an if: the common type of its branches, WT_VOID if a branch has
// no value (or there is no else), WT_MIXED if the branches disagree
static EVal if_value(const EVal &cond, const EVal &then_v, const EVal *else_v) {
	int t;
	if (!else_v) {
		t = WT_VOID;
	} else {
		int a = then_v.type, b = else_v->type;
		if (then_v.kind == K_NONE || else_v->kind == K_NONE || a == WT_VOID || b == WT_VOID)
			t = WT_VOID;
		else if (a == WT_MIXED || b == WT_MIXED)
			t = WT_MIXED;
		else {
			int c = common_type(a, b);
			t = c < 0 ? WT_MIXED : c;
		}
	}
	Expr *e = new_expr(E_IF, t);
	e->a = cond.node;
	e->b = then_v.node;
	e->c = else_v ? else_v->node : NULL;
	return ev(t, K_IF, e);
}

static bool begin_match(const EVal &subject) {
	if (!use_value(subject)) return false;
	if (is_struct(subject.type) || is_list(subject.type)) {
		fprintf(stderr, "type error: 'match' works on numbers, strings and bools, not %s\n", type_name(subject.type));
		return false;
	}
	MatchFrame m;
	m.subject = subject.type;
	m.node = new_expr(E_MATCH, WT_VOID);
	m.node->a = subject.node;
	matches.push_back(m);
	return true;
}

// one arm's pattern; `key` spots repeated patterns
static bool match_pattern(bool wildcard, const Value &v, const std::string &key) {
	MatchFrame &m = matches.back();
	if (m.wildcard) {
		fprintf(stderr, "error: this match arm comes after '_' and can never be reached\n");
		return false;
	}
	m.pending = MatchArm();
	if (wildcard) {
		m.wildcard = true;
		m.pending.wildcard = true;
		return true;
	}
	int ct = common_type(m.subject, v.type);
	if (ct < 0) {
		fprintf(stderr, "type error: a %s pattern cannot match a %s value\n", type_name(v.type), type_name(m.subject));
		return false;
	}
	if (!m.seen.insert(key).second) {
		fprintf(stderr, "error: the pattern %s appears twice in this match\n", key.c_str());
		return false;
	}
	m.pending.pattern = v;
	m.pending.compare_type = ct;
	return true;
}

static void match_arm(const EVal &v) {
	MatchFrame &m = matches.back();
	m.pending.body = v.node;
	m.node->arms.push_back(m.pending);

	if (v.kind == K_NONE || v.type == WT_VOID) {
		m.no_value = true;
	} else if (v.type == WT_MIXED) {
		m.mixed = true;
	} else if (!m.any_arm || m.type < 0) {
		m.type = v.type;
	} else {
		int c = common_type(m.type, v.type);
		if (c < 0) m.mixed = true;
		else m.type = c;
	}
	m.any_arm = true;
}

static EVal end_match(void) {
	MatchFrame m = matches.back();
	matches.pop_back();

	bool covers_bool = m.subject == WT_BOOL && m.seen.count("true") && m.seen.count("false");
	if (!m.wildcard && !covers_bool) {
		fprintf(stderr, "error: this match needs a '_' arm for the values its patterns don't cover\n");
		return ERR;
	}
	int t;
	if (m.no_value || !m.any_arm) t = WT_VOID;
	else if (m.mixed) t = WT_MIXED;
	else t = m.type;
	m.node->type = t;
	return ev(t, K_MATCH, m.node);
}

// a for loop has its own scope, for the variables declared in its first part
static void begin_for(void) {
	push_scope();
	loop_depth++;
}

static void end_for(void) {
	pop_scope();
	if (loop_depth > 0) loop_depth--;
}

static bool check_loop(const char *what) {
	if (loop_depth > 0) return true;
	fprintf(stderr, "error: '%s' can only be used inside a for loop\n", what);
	return false;
}

static Stmt *make_for(Stmt *init, Expr *cond, Stmt *post, const EVal &body) {
	Stmt *s = new_stmt(S_FOR);
	s->init = init;
	s->expr = cond;
	s->post = post;
	s->body = body.node;
	return s;
}

/* ---- functions ---- */

static void add_param(char *cname, int type) {
	pending_params.push_back(std::make_pair(std::string(cname), type));
	free(cname);
}

// does NOT free `cname`: the parser still owns it (see the function rule)
static bool begin_function(const char *cname, int ret) {
	std::string name = global_name(cname);
	bool ok = true;

	if (functions.count(name)) {
		fprintf(stderr, "error: function '%s' is already defined\n", name.c_str());
		ok = false;
	} else if (name == "main" && (!pending_params.empty() || ret != -1)) {
		fprintf(stderr, "error: 'main' must take no parameters and have no return type\n");
		ok = false;
	} else {
		scopes.push_back(Scope());
		for (size_t i = 0; i < pending_params.size() && ok; i++)
			ok = declare_in_scope(pending_params[i].first, pending_params[i].second, -1, false);

		if (!ok) {
			scopes.pop_back();
		} else {
			FuncSig sig;
			sig.ret = ret;
			for (size_t i = 0; i < pending_params.size(); i++)
				sig.params.push_back(pending_params[i].second);
			functions[name] = sig;
			current_ret = ret;
			loop_depth = 0;

			current_function = new_function();
			current_function->name = name;
			current_function->params = pending_params;
			current_function->ret = ret;
		}
	}
	pending_params.clear();
	return ok;
}

// `body` is the function's block; its kind tells what is on the last line
static bool end_function(const EVal &body) {
	Function *f = current_function;
	pop_scope();
	current_ret = -2;
	current_function = NULL;
	if (body.kind == K_VALUE) {
		fprintf(stderr, "error: the last line of '%s' is a value that is not used (did you mean 'return ...'?)\n",
		        f->name.c_str());
		return false;
	}
	f->body = body.node;
	wham_register_function(f);
	return true;
}

static Stmt *make_return(const EVal *src) {
	if (current_ret == -2) {
		fprintf(stderr, "error: 'return' outside of a function\n");
		return NULL;
	}
	if (!src) {
		if (current_ret >= 0) {
			fprintf(stderr, "error: this function returns %s, so 'return' needs a value\n", type_name(current_ret));
			return NULL;
		}
	} else {
		if (current_ret == -1) {
			fprintf(stderr, "error: this function has no return type, so it cannot return a value\n");
			return NULL;
		}
		if (!use_value(*src)) return NULL;
		if (!compatible(current_ret, src->type)) {
			fprintf(stderr, "type error: cannot return %s value from a function returning %s\n",
			        type_name(src->type), type_name(current_ret));
			return NULL;
		}
	}
	Stmt *s = new_stmt(S_RETURN);
	s->type = current_ret;
	s->expr = src ? src->node : NULL;
	return s;
}

/* ---- calls ---- */

static void begin_call(void) {
	call_args.push_back(std::vector<Expr *>());
}

static bool add_arg(const EVal &v) {
	if (!use_value(v)) return false;
	call_args.back().push_back(v.node);
	return true;
}

// checks a call of the function stored as `full` (shown to the user as `shown`)
static EVal finish_call(const std::string &full, const std::string &shown) {
	std::vector<Expr *> args = call_args.back();
	call_args.pop_back();

	auto it = functions.find(full);
	if (it == functions.end()) {
		fprintf(stderr, "error: function '%s' is not defined (a function must be defined before it is called)\n",
		        shown.c_str());
		return ERR;
	}
	const FuncSig &sig = it->second;

	if (args.size() != sig.params.size()) {
		fprintf(stderr, "error: function '%s' takes %d argument(s), but %d given\n",
		        shown.c_str(), (int)sig.params.size(), (int)args.size());
		return ERR;
	}
	for (size_t i = 0; i < args.size(); i++) {
		if (!compatible(sig.params[i], args[i]->type)) {
			fprintf(stderr, "type error: argument %d of '%s' must be %s, got %s\n",
			        (int)i + 1, shown.c_str(), type_name(sig.params[i]), type_name(args[i]->type));
			return ERR;
		}
	}
	int t = sig.ret >= 0 ? sig.ret : WT_VOID;
	Expr *e = new_expr(E_CALL, t);
	e->name = full;
	e->args = args;
	return ev(t, K_CALL, e);
}

static EVal end_call(char *cname) {
	std::string name(cname);
	free(cname);
	return finish_call(global_name(name), name);
}

// module.function(args)
static EVal end_module_call(const EVal &obj, char *cname) {
	std::string name(cname);
	free(cname);
	if (obj.type != WT_MODULE) {
		call_args.pop_back();
		fprintf(stderr, "error: cannot call '.%s(...)' on a value of type %s; only imported modules have functions\n",
		        name.c_str(), type_name(obj.type));
		return ERR;
	}
	std::string full = std::string(obj.text) + "." + name;
	return finish_call(full, full);
}

// import "dir/drip.wham" makes the module `drip`; the file is read right after this line
static bool add_import(char *cpath) {
	std::string path(cpath);
	free(cpath);

	std::string name = path;
	size_t slash = name.find_last_of('/');
	if (slash != std::string::npos) name = name.substr(slash + 1);
	if (name.size() > 5 && name.compare(name.size() - 5, 5, ".wham") == 0)
		name = name.substr(0, name.size() - 5);

	bool valid = !name.empty() && !isdigit((unsigned char)name[0]);
	for (size_t i = 0; i < name.size(); i++)
		if (!isalnum((unsigned char)name[i]) && name[i] != '_') valid = false;
	if (!valid) {
		fprintf(stderr, "error: cannot import \"%s\": the file name must be a valid name (letters, digits, _)\n",
		        path.c_str());
		return false;
	}
	if (!modules.insert(name).second) {
		fprintf(stderr, "error: module '%s' is imported twice\n", name.c_str());
		return false;
	}
	pending_import = path;
	module_stack.push_back(name);
	return true;
}

static bool load_pending_import(void) {
	if (pending_import.empty()) return true;
	std::string path = pending_import;
	pending_import.clear();
	if (!wham_lexer_include(path.c_str())) {
		fprintf(stderr, "error: cannot open imported file \"%s\"\n", path.c_str());
		return false;
	}
	return true;
}

void wham_module_done(void) {
	if (!module_stack.empty()) module_stack.pop_back();
}

/* ---- entry point ---- */

static bool check_entry_point(void) {
	if (!functions.count("main")) {
		fprintf(stderr, "error: no entry point: the program must define 'func main()'\n");
		return false;
	}
	return true;
}
