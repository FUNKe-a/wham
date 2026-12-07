cmake_minimum_required(VERSION 4.3)

project(wham
  VERSION 0.1.0
  LANGUAGES CXX
)

include(cmake/options.cmake)

find_package(BISON 3.6 REQUIRED)
find_package(FLEX REQUIRED)

if(NOT CMAKE_BUILD_TYPE)
	set(CMAKE_BUILD_TYPE Release)
endif()

bison_target(parser
	grammar/wham_parse.y
	${bin_dir}/wham_parse.cpp
	DEFINES_FILE
		${bin_dir}/wham_parse.tab.hpp
)
flex_target(scanner
	grammar/wham_scan.l
	${bin_dir}/wham_scan.cpp
)
add_flex_bison_dependency(scanner parser)

add_library(grammar STATIC)
target_sources(grammar
	PRIVATE
		${FLEX_scanner_OUTPUTS}
		${BISON_parser_OUTPUT_SOURCE}
	PUBLIC
		FILE_SET HEADERS
		BASE_DIRS ${bin_dir} ${CMAKE_CURRENT_SOURCE_DIR}/src
		FILES
			${BISON_parser_OUTPUT_HEADER}
			${FLEX_scanner_OUTPUT_HEADER}
			src/wham_ast.hpp
)

add_executable(wham)
target_sources(wham
	PRIVATE
		src/main.cpp
		src/wham_interp.cpp
)
target_link_libraries(wham
	PRIVATE
		grammar
)
target_link_options(wham
	PRIVATE
		-static-libstdc++ 
		-static-libgcc
)
