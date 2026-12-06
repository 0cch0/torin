package main

import "bencode"
import "core:encoding/endian"
import "core:encoding/hex"
import "core:fmt"
import "core:math/rand"
import "core:mem"
import "core:nbio"
import "core:net"

Session :: struct {
	id:        [20]byte,
	info_hash: [20]byte,
	handshake: [68]byte,
	tracker:   net.Endpoint,
	peers:     map[net.Endpoint]^Peer,
}

Peer :: struct {
	state:    Peer_State,
	socket:   net.TCP_Socket,
	session:  ^Session,
	send:     Buffer,
	recv:     Buffer,
	id:       [20]byte,
	unchoked: bool,
}

Peer_State :: enum {
	Init,
	Dialing,
	Open,
	Handshake,
	Connected,
	Closing,
	Close,
}

Peer_Message :: enum {
	Choke,
	Unchoke,
	Interested,
	Not_Interested,
	Have,
	Bitfield,
	Request,
	Piece,
	Cancel,
	Extended = 20,
}

main :: proc() {
	s := new(Session)
	session_init(s, "224BF45881252643DFC2E71ABC7B2660A21C68C4", "udp://zer0day.ch:1337/announce")
	session_get_peers(s)

	nbio.acquire_thread_event_loop()
	defer nbio.release_thread_event_loop()

	for {
		nbio.tick(0)
		for endpoint, peer in s.peers {
			#partial switch peer.state {
			case .Init:
				peer_dial(endpoint, peer)
			case .Open:
				peer_handshake(peer)
			}
		}
	}

}

session_init :: proc(session: ^Session, info_hash_string: string, tracker_url: string) {
	// random client id
	n := rand.read(session.id[:])
	assert(n == 20)

	// decode info hash
	bytes := transmute([]byte)info_hash_string
	info_hash, ok := hex.decode(bytes)
	assert(ok)
	copy(session.info_hash[:], info_hash)

	// make handshake bytes
	session.handshake[0] = 19
	copy(session.handshake[1:20], "BitTorrent protocol")
	copy(session.handshake[28:48], session.info_hash[:])
	copy(session.handshake[48:68], session.id[:])
	// ut_metadata turn on bit 4 in reserved byte 5
	session.handshake[20 + 5] |= 1 << 4

	// parse tracker endpoint
	_, host, _, _, _ := net.split_url(tracker_url)
	ep4, _, err := net.resolve(host)
	assert(err == nil)
	session.tracker = ep4
}

session_get_peers :: proc(session: ^Session) {
	socket, _ := net.create_socket(.IP4, .UDP)

	b1, b2: [16]byte
	endian.put_u64(b1[0:8], .Big, 0x41727101980)
	endian.put_u32(b1[12:16], .Big, rand.uint32())

	net.send(socket, b1[:], session.tracker)
	net.recv(socket, b2[:])

	is_same_tx_id := mem.compare(b1[12:16], b2[4:8]) == 0
	assert(is_same_tx_id)
	connection_id := b2[8:16]

	b3: [98]byte
	copy(b3[0:8], connection_id)
	endian.put_u32(b3[8:12], .Big, 1)
	endian.put_u32(b3[12:16], .Big, rand.uint32())
	copy(b3[16:36], session.info_hash[:])
	copy(b3[36:56], session.id[:])
	endian.put_i32(b3[92:96], .Big, -1)

	net.send(socket, b3[:], session.tracker)

	b4: [2000]byte
	read_bytes, _, _ := net.recv(socket, b4[:])
	assert(read_bytes >= 20)

	for i := 20; i < read_bytes; i += 6 {
		endpoint: net.Endpoint
		endpoint.address = net.IP4_Address({b4[i], b4[i + 1], b4[i + 2], b4[i + 3]})
		endpoint.port = int(endian.unchecked_get_u16be(b4[i + 4:i + 6]))
		if endpoint not_in session.peers {
			new_peer := new(Peer)
			new_peer.session = session
			session.peers[endpoint] = new_peer
		}
	}
}

peer_dial :: proc(endpoint: net.Endpoint, peer: ^Peer) {
	peer.state = .Dialing
	nbio.dial_poly(endpoint, peer, proc(op: ^nbio.Operation, peer: ^Peer) {
		if op.dial.err != nil {
			peer_close(peer)
			return
		}
		peer.socket = op.dial.socket
		peer.state = .Open
	})
}

peer_close :: proc(peer: ^Peer) {
	peer.state = .Closing
	nbio.close_poly(peer.socket, peer, proc(op: ^nbio.Operation, peer: ^Peer) {
		peer.state = .Close
	})
}

peer_handshake :: proc(peer: ^Peer) {
	peer.state = .Handshake
	nbio.send_poly(
		peer.socket,
		{peer.session.handshake[:]},
		peer,
		proc(op: ^nbio.Operation, peer: ^Peer) {
			if op.send.err != nil {
				peer_close(peer)
			}
		},
		all = true,
	)
	peer_recv(peer)
}

peer_recv :: proc(peer: ^Peer) {
	nbio.recv_poly(
		peer.socket,
		{buffer_writable(&peer.recv)},
		peer,
		proc(op: ^nbio.Operation, peer: ^Peer) {
			if op.recv.err != nil {
				peer_close(peer)
				return
			}

			buffer_commit(&peer.recv, op.recv.received)

			if buffer_length(&peer.recv) >= 68 && peer.state == .Handshake {
				handshake := peer.session.handshake[:]
				handshake_recv := buffer_next(&peer.recv, 68)
				same_protocol := mem.compare(handshake[:20], handshake_recv[:20]) == 0
				same_info_hash := mem.compare(handshake[28:48], handshake_recv[28:48]) == 0
				if !same_protocol || !same_info_hash {
					peer_close(peer)
					return
				}
				copy(peer.id[:], handshake_recv[48:])
				peer.state = .Connected
			}

			for peer.state == .Connected {
				if buffer_length(&peer.recv) < 4 do break

				prefix := endian.get_u32(buffer_slice(&peer.recv)[:4], .Big) or_break
				prefix_length := int(prefix)
				if prefix_length == 0 {
					buffer_compact(&peer.recv)
					continue
				}

				if buffer_length(&peer.recv) < 4 + prefix_length do break

				buffer_next(&peer.recv, 4)
				message := Peer_Message(buffer_next(&peer.recv, 1)[0])
				payload := buffer_next(&peer.recv, prefix_length - 1)

				#partial switch message {
				case .Choke:
					peer.unchoked = false
				case .Unchoke:
					peer.unchoked = true
				case .Extended:
					_message := payload[0]
					_payload := payload[1:]

					if _message == 0 {
						value := bencode.decode(_payload) or_break
						m := value.(bencode.Dict)
						metadata_size := m["metadata_size"].(int)
						num_pieces := (metadata_size + ((1 << 14) - 1)) / (1 << 14)

						for i in 0 ..< num_pieces {
							// todo
							// request info bytes pieces
							buf: []byte


							// nbio.send_poly(
							// 	peer.socket,
							// 	{buf},
							// 	peer,
							// 	proc(op: ^nbio.Operation, peer: ^Peer) {

							// 	},
							// )
						}
					}
				}

				buffer_compact(&peer.recv)
			}

			peer_recv(peer)
		},
	)
}
