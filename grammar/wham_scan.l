%option noyywrap
%option stack
%option noyy_top_state

%{
	#include <stdio.h>
	#include <stdlib.h>
	#include <string.h>
	#include <errno.h>
	#include <string>
	#include <vector>
	#include "wham_parse.tab.hpp"

	// import "file.wham": the parser calls wham_lexer_include right after the
	// import's line; the file is read in place, then reading goes on after the import.
	static std::vector<FILE *> include_files;
	static std::vector<std::string> source_dirs(1, "");   // directory of each file being read ("" = current)

	// Newline rule: a newline ends a statement only if the line's last token could
	// end one (a name, a literal, ')', ']', '}', '++', '--', return, break,
	// continue) and we are not inside ( ) or [ ].
	// Any other newline is plain whitespace, so a line ending in an operator,
	// '=', ',' or '{' simply continues onto the next line.
	//
	// A newline is also ignored when the next thing in the file is '}', '{' or
	// 'else'. So the last statement of a block needs no terminator, `else` and
	// a block's `{` may go on the next line, and if/match can be used as values:
	// `string s = if c { "a" } else { "b" }` ends at the newline after its last '}'.
	static int last_ends = 0;    // was the previous token one that can end a statement?
	static int paren_depth = 0;  // ( ) and [ ] depth inside the current { } block

	// '{' starts a fresh paren depth, so statements inside a block are still split
	// by newlines even when the block itself sits inside ( ), e.g. f(if c { ... } else { ... }).
	// '}' restores the depth that was current when its '{' was read.
	static std::vector<int> saved_depths;

	#define RET(t) do { last_ends = 0; return (t); } while (0)
	#define END(t) do { last_ends = 1; return (t); } while (0)
%}

DIGIT     [0-9]
ID        [a-zA-Z_][a-zA-Z0-9_]*
LCOMMENT  "//"[^\n]*
BCOMMENT  "/*"([^*]|"*"+[^*/])*"*"+"/"
SKIP      ([ \t\r\n]|{LCOMMENT}|{BCOMMENT})

	/* Commands: `<~ echo ${x} > out.txt`
	   After <~ (also <~= and <~&) the rest of the line is raw shell text (CMD
	   state), returned as TEXT pieces. `${` starts an interpolation (INTERP state)
	   that holds just a variable or a field path, like ${x} or ${p.x}, up to the `}`.
	   The command ends at the end of the line; a `\` right before the newline
	   continues it on the next line. Any other `\x` is passed to the shell as is,
	   so `\${x}` reaches the shell as a literal `${x}`. A `//` after a space or
	   tab starts a comment; a `//` right after other text (as in http://...) is
	   part of the command.

	   Strings: "Hello ${name}!"
	   Same idea (STR state): TEXT pieces and ${name}, between STR_START and STR_END.
	   Escapes: \n \t \" \\ and \$ (a literal $, so "\${x}" is the text ${x}). */
%x CMD
%x STR
%x INTERP

%%

"<~="[ \t]*  { yy_push_state(CMD); RET(CMD_CAPTURE); }
"<~&"[ \t]*  { yy_push_state(CMD); RET(CMD_BG); }
"<~"[ \t]*   { yy_push_state(CMD); RET(CMD_RUN); }
"~>"         { RET(READ); }

<CMD>{
	[^$\\\n \t]+    { yylval.sval = strdup(yytext); RET(TEXT); }
	[ \t]+          { yylval.sval = strdup(yytext); RET(TEXT); }
	[ \t]+"//"[^\n]*  { /* comment after a command (`//` right after text, as in URLs, is kept) */ }
	"${"        { yy_push_state(INTERP); RET(INTERP_START); }
	"$"         { yylval.sval = strdup("$"); RET(TEXT); }
	\\\n        { /* line continuation: drop the backslash and newline */ }
	\\.|\\      { yylval.sval = strdup(yytext); RET(TEXT); }
	\n          { yy_pop_state(); RET(NEWLINE); }
	<<EOF>>     { yy_pop_state(); RET(NEWLINE); }
}

\"          { yy_push_state(STR); RET(STR_START); }

<STR>{
	[^\"\\$\n]+ { yylval.sval = strdup(yytext); RET(TEXT); }
	"${"        { yy_push_state(INTERP); RET(INTERP_START); }
	"$"         { yylval.sval = strdup("$"); RET(TEXT); }
	\\n         { yylval.sval = strdup("\n"); RET(TEXT); }
	\\t         { yylval.sval = strdup("\t"); RET(TEXT); }
	\\\"        { yylval.sval = strdup("\""); RET(TEXT); }
	\\\\        { yylval.sval = strdup("\\"); RET(TEXT); }
	\\\$        { yylval.sval = strdup("$"); RET(TEXT); }
	\\.|\\      {
					fprintf(stderr, "error: unknown escape '%s' in a string (use \\n \\t \\\" \\\\ or \\$)\n", yytext);
					RET(YYUNDEF);
				}
	\"          { yy_pop_state(); END(STR_END); }
	\n          {
					fprintf(stderr, "error: string is not closed with '\"' on the same line\n");
					RET(YYUNDEF);
				}
	<<EOF>>     {
					fprintf(stderr, "error: string is not closed with '\"'\n");
					BEGIN(INITIAL);
					RET(YYUNDEF);
				}
}

<INTERP>{
	[ \t]+      { /* ignore whitespace */ }
	{ID}        { yylval.sval = strdup(yytext); RET(ID); }
	"."         { RET(DOT); }
	"}"         { yy_pop_state(); RET(INTERP_END); }
	\n          {
					fprintf(stderr, "error: '${' is not closed with '}' on the same line\n");
					RET(YYUNDEF);
				}
	<<EOF>>     {
					fprintf(stderr, "error: '${' is not closed with '}'\n");
					BEGIN(INITIAL);
					RET(YYUNDEF);
				}
	.           {
					fprintf(stderr, "error: only a variable or a field (like ${x} or ${p.x}) can go inside ${ }, found '%s'\n", yytext);
					RET(YYUNDEF);
				}
}

{LCOMMENT}  { /* comment; the newline after it still ends the statement */ }
{BCOMMENT}  {
				/* a comment spanning lines counts as a newline */
				if (strchr(yytext, '\n') && last_ends && paren_depth == 0) { last_ends = 0; return NEWLINE; }
			}
"/*"        {
				fprintf(stderr, "error: comment is not closed with '*/'\n");
				RET(YYUNDEF);
			}

"string"    { RET(T_STRING); }
"int"       { RET(T_INT); }
"int32"     { RET(T_INT32); }
"int64"     { RET(T_INT64); }
"uint"      { RET(T_UINT); }
"uint32"    { RET(T_UINT32); }
"uint64"    { RET(T_UINT64); }
"float"     { RET(T_FLOAT); }
"bool"      { RET(T_BOOL); }
"byte"      { RET(T_BYTE); }

"func"      { RET(T_FUNC); }
"return"    { END(T_RETURN); }
"struct"    { RET(T_STRUCT); }
"if"        { RET(T_IF); }
"else"      { RET(T_ELSE); }
"match"     { RET(T_MATCH); }
"for"       { RET(T_FOR); }
"break"     { END(T_BREAK); }
"continue"  { END(T_CONTINUE); }
"import"    { RET(T_IMPORT); }
"const"     { RET(T_CONST); }

"true"      { yylval.bval = true;  END(V_BOOL); }
"false"     { yylval.bval = false; END(V_BOOL); }

{DIGIT}+ 			{
					/* parsed as uint64 so every integer type's range fits */
					errno = 0;
					yylval.ui64val = strtoull(yytext, NULL, 10);
					if (errno == ERANGE) {
						fprintf(stderr, "error: integer literal %s is too large (max 18446744073709551615)\n", yytext);
						RET(YYUNDEF);   /* makes the parser stop with a syntax error */
					}
					END(V_INT);
				}
{DIGIT}+\.{DIGIT}+ 	{ yylval.fval = strtod(yytext, NULL); END(V_FLOAT); }

"_"         { RET(UNDERSCORE); }   /* the catch-all pattern of match; must come before {ID} */
{ID} 		{ yylval.sval = strdup(yytext); END(ID); }

"=>"		{ RET(ARROW); }
"="			{ RET(ASSIGN); }
"("			{ paren_depth++; RET(LPAREN); }
")"			{ if (paren_depth > 0) paren_depth--; END(RPAREN); }
"["			{ paren_depth++; RET(LBRACKET); }
"]"			{ if (paren_depth > 0) paren_depth--; END(RBRACKET); }
"{"			{ saved_depths.push_back(paren_depth); paren_depth = 0; RET(LBRACE); }
"}"			{
				if (!saved_depths.empty()) { paren_depth = saved_depths.back(); saved_depths.pop_back(); }
				END(RBRACE);
			}
","			{ RET(COMMA); }
"."			{ RET(DOT); }
":"			{ RET(COLON); }
";"			{ RET(SEMI); }
"+"			{ RET(PLUS); }
"-"			{ RET(MINUS); }
"*"			{ RET(STAR); }
"/"			{ RET(SLASH); }
"%"			{ RET(PERCENT); }

"<<"			{ RET(SHL); }
">>"			{ RET(SHR); }
"&"			{ RET(BAND); }
"|"			{ RET(BOR); }
"^"			{ RET(BXOR); }

"=="			{ RET(EQ); }
"!="			{ RET(NE); }
"<"			{ RET(LT); }
"<="			{ RET(LE); }
">"			{ RET(GT); }
">="			{ RET(GE); }

"&&"			{ RET(AND); }
"||"			{ RET(OR); }
"!"			{ RET(NOT); }

"+="			{ RET(PLUS_ASSIGN); }
"-="			{ RET(MINUS_ASSIGN); }
"*="			{ RET(STAR_ASSIGN); }
"/="			{ RET(SLASH_ASSIGN); }
"%="			{ RET(PERCENT_ASSIGN); }

"++"			{ END(INC); }
"--"			{ END(DEC); }

[ \t\r]+   { /* ignore whitespace */ }

	/* a newline right before '}', '{' or 'else' (comments and blank lines in
	   between are skipped) never ends a statement; see the top of the file */
\n/{SKIP}*[{}]                      { }
\n/{SKIP}*"else"[^a-zA-Z0-9_]       { }

\n          { if (last_ends && paren_depth == 0) { last_ends = 0; return NEWLINE; } }

<<EOF>>     {
                /* end the last statement even without a trailing newline */
                paren_depth = 0;
                saved_depths.clear();
                if (last_ends) { last_ends = 0; return NEWLINE; }
                if (include_files.empty()) return 0;

                /* end of an imported file: go back to the file that imported it */
                yypop_buffer_state();
                fclose(include_files.back());
                include_files.pop_back();
                source_dirs.pop_back();
                wham_module_done();
            }

.           { printf("Unknown character: %s\n", yytext); }

%%

// forget any half-finished line or imported file, e.g. after an aborted parse
void wham_reset_lexer(void) {
	last_ends = 0;
	paren_depth = 0;
	saved_depths.clear();
	yy_start_stack_ptr = 0;   // leave any half-read string or command
	BEGIN(INITIAL);
	while (!include_files.empty()) {
		yypop_buffer_state();
		fclose(include_files.back());
		include_files.pop_back();
	}
	source_dirs.resize(1);
}

static std::string dir_of(const std::string &path) {
	size_t slash = path.find_last_of('/');
	return slash == std::string::npos ? "" : path.substr(0, slash + 1);
}

// imports are found relative to the file that contains them
void wham_set_source_path(const char *path) {
	source_dirs.resize(1);
	source_dirs[0] = dir_of(path);
}

bool wham_lexer_include(const char *path) {
	std::string full = path;
	if (full.empty() || full[0] != '/') full = source_dirs.back() + full;
	FILE *f = fopen(full.c_str(), "r");
	if (!f) return false;

	include_files.push_back(f);
	source_dirs.push_back(dir_of(full));
	yypush_buffer_state(yy_create_buffer(f, YY_BUF_SIZE));
	last_ends = 0;
	return true;
}
