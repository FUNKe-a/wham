// wham: runs a Wham program.
//   wham program.wham      parse, type-check and run
//   wham --check file      only parse and type-check
#include <cstdio>
#include <cstring>

#include "wham_parse.tab.hpp"

extern FILE *yyin;
extern int yyparse();

int main(int argc, char **argv) {
	bool check_only = argc > 1 && strcmp(argv[1], "--check") == 0;
	const char *path = argc > (check_only ? 2 : 1) ? argv[check_only ? 2 : 1] : NULL;
	if (!path) {
		fprintf(stderr, "usage: wham [--check] program.wham\n");
		return 2;
	}

	yyin = fopen(path, "r");
	if (!yyin) {
		perror(path);
		return 2;
	}
	wham_set_source_path(path);   // imports are found next to the program
	wham_reset_symbols();

	if (yyparse() != 0) return 1;   // the error was already printed
	if (check_only) return 0;
	return wham_run();
}
