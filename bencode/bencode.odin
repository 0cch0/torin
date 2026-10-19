package Bencode

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"

Value :: union {
	string,
	int,
	List,
	Dict,
}

List :: [dynamic]Value
Dict :: map[string]Value

Error :: enum {
	None,
	Unexpected_EOF,
	Invalid_Char,
	Invalid_Integer,
	Invalid_Length,
}

Parse_Context :: struct {
	data:      []byte,
	cursor:    int,
	allocator: mem.Allocator,
}

decode :: proc(data: []byte, allocator := context.allocator) -> (Value, Error) {
	ctx := new(Parse_Context, allocator)
	ctx.data = data
	ctx.allocator = allocator
	return parse_value(ctx)
}

parse_value :: proc(ctx: ^Parse_Context) -> (Value, Error) {
	if ctx.cursor >= len(ctx.data) {
		return nil, .Unexpected_EOF
	}

	first_char := ctx.data[ctx.cursor]

	switch first_char {
	case 'i':
		return parse_integer(ctx)
	case 'l':
		return parse_list(ctx)
	case 'd':
		return parse_dict(ctx)
	case '0' ..= '9':
		return parse_string(ctx)
	case:
		return nil, .Invalid_Char
	}
}

parse_integer :: proc(ctx: ^Parse_Context) -> (value: int, error: Error) {
	// Format: i<digits>e
	ctx.cursor += 1 // skip 'i'

	start_idx := ctx.cursor
	for ctx.cursor < len(ctx.data) && ctx.data[ctx.cursor] != 'e' {
		ctx.cursor += 1
	}

	if ctx.cursor >= len(ctx.data) {
		error = .Unexpected_EOF
		return
	}

	ok: bool
	value, ok = strconv.parse_int(string(ctx.data[start_idx:ctx.cursor]))
	if !ok {
		error = .Invalid_Integer
		return
	}

	ctx.cursor += 1 // skip 'e'

	return
}

parse_string :: proc(ctx: ^Parse_Context) -> (value: string, error: Error) {
	// Format: <length>:<string>
	start_idx := ctx.cursor
	for ctx.cursor < len(ctx.data) && ctx.data[ctx.cursor] != ':' {
		ctx.cursor += 1
	}

	if ctx.cursor >= len(ctx.data) {
		error = .Unexpected_EOF
		return
	}

	length_bytes := ctx.data[start_idx:ctx.cursor]
	length, ok := strconv.parse_int(string(length_bytes))
	if !ok {
		error = .Invalid_Length
		return
	}

	ctx.cursor += 1 // skip ':'

	if ctx.cursor + length > len(ctx.data) {
		error = .Unexpected_EOF
		return
	}

	start_index := ctx.cursor
	ctx.cursor += length

	value = strings.clone(string(ctx.data[start_index:ctx.cursor]), ctx.allocator)
	return
}

parse_list :: proc(ctx: ^Parse_Context) -> (list: List, error: Error) {
	list = make(List, ctx.allocator)

	// Format: l<list>e
	ctx.cursor += 1 // skip 'l'

	for ctx.cursor < len(ctx.data) && ctx.data[ctx.cursor] != 'e' {
		item := parse_value(ctx) or_return
		append(&list, item)
	}

	if ctx.cursor >= len(ctx.data) {
		error = .Unexpected_EOF
		return
	}

	ctx.cursor += 1 // skip 'e'

	return
}

parse_dict :: proc(ctx: ^Parse_Context) -> (dict: Dict, error: Error) {
	dict = make(Dict, ctx.allocator)

	// Format: d<map[string]Value>e
	ctx.cursor += 1 // skip 'd'

	for ctx.cursor < len(ctx.data) && ctx.data[ctx.cursor] != 'e' {
		key := parse_string(ctx) or_return
		value := parse_value(ctx) or_return
		dict[key] = value
	}

	if ctx.cursor >= len(ctx.data) {
		error = .Unexpected_EOF
		return
	}

	ctx.cursor += 1 // skip 'e'

	return
}
