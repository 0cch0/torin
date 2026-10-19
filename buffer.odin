package main

BUFFER_SIZE :: 1 << 15

Buffer :: struct {
	data:   [BUFFER_SIZE]byte, // 32KiB
	size:   int,
	offset: int,
}

buffer_writable :: proc(b: ^Buffer) -> []byte {
	return b.data[b.size:]
}

buffer_commit :: proc(b: ^Buffer, n: int) {
	b.size = min(b.size + n, BUFFER_SIZE)
}

buffer_length :: proc(b: ^Buffer) -> int {
	return b.size - b.offset
}

buffer_next :: proc(b: ^Buffer, n: int) -> []byte {
	next := min(n, buffer_length(b))
	result := b.data[b.offset:b.offset + next]
	b.offset += next
	return result
}

buffer_slice :: proc(b: ^Buffer) -> []byte {
	return b.data[b.offset:b.size]
}

buffer_compact :: proc(b: ^Buffer) {
	if b.offset > 0 {
		copy(b.data[:], b.data[b.offset:b.size])
		b.size = b.size - b.offset
		b.offset = 0
	}
}
