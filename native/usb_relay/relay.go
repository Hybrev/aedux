package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"net"
	"os"
	"strings"
	"sync"

	"github.com/pion/logging"
	"github.com/pion/turn/v4"
)

const relayRealm = "aedux-usb"

type iceCredential struct {
	URL      string `json:"url"`
	Username string `json:"username"`
	Password string `json:"password"`
}

type relay struct {
	server         *turn.Server
	allocations    *allocationPorts
	host, receiver iceCredential
}

func (r *relay) close() {
	r.allocations.close()
	_ = r.server.Close()
}

func credential(role string, addr net.Addr) (iceCredential, error) {
	var secret [24]byte
	_, err := rand.Read(secret[:])
	return iceCredential{"turn:" + addr.String() + "?transport=udp", role, hex.EncodeToString(secret[:])}, err
}

func startRelay(ctx context.Context, ip net.IP, port int, link net.ListenConfig) (*relay, error) {
	receiver, err := link.ListenPacket(ctx, "udp4", endpoint(ip.String(), port))
	if err != nil {
		return nil, err
	}
	host, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		receiver.Close()
		return nil, err
	}
	result, err := serveRelay(ip, host, receiver)
	if err != nil {
		host.Close()
		receiver.Close()
	}
	return result, err
}

func serveRelay(ip net.IP, host, receiver net.PacketConn) (*relay, error) {
	hostKey, err := credential("host", host.LocalAddr())
	if err != nil {
		return nil, err
	}
	receiverKey, err := credential("receiver", receiver.LocalAddr())
	if err != nil {
		return nil, err
	}
	allocations := &allocationPorts{ip: ip, ports: make(map[int]*net.UDPConn)}
	permission := func(_ net.Addr, peer net.IP) bool { return ip.Equal(peer) }
	log := logging.NewDefaultLoggerFactory()
	log.Writer = os.Stderr
	server, err := turn.NewServer(turn.ServerConfig{
		Realm: relayRealm, LoggerFactory: log,
		AuthHandler: func(username, realm string, _ net.Addr) ([]byte, bool) {
			if realm != relayRealm {
				return nil, false
			}
			for _, key := range []iceCredential{hostKey, receiverKey} {
				if username == key.Username {
					return turn.GenerateAuthKey(username, realm, key.Password), true
				}
			}
			return nil, false
		},
		PacketConnConfigs: []turn.PacketConnConfig{
			{PacketConn: host, RelayAddressGenerator: allocations, PermissionHandler: permission},
			{PacketConn: receiver, RelayAddressGenerator: allocations, PermissionHandler: permission},
		},
	})
	if err != nil {
		return nil, err
	}
	return &relay{server, allocations, hostKey, receiverKey}, nil
}

type allocationPorts struct {
	ip     net.IP
	mu     sync.Mutex
	ports  map[int]*net.UDPConn
	closed bool
}

func (*allocationPorts) Validate() error { return nil }

func (*allocationPorts) AllocateConn(string, int) (net.Conn, net.Addr, error) {
	return nil, nil, errors.New("USB relay supports UDP allocations")
}

func (a *allocationPorts) AllocatePacketConn(network string, _ int) (net.PacketConn, net.Addr, error) {
	if !strings.HasPrefix(network, "udp") {
		return nil, nil, errors.New("expected a UDP relay socket")
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.closed || len(a.ports) >= 16 {
		return nil, nil, errors.New("USB relay allocation limit reached")
	}
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: a.ip})
	if err != nil {
		return nil, nil, err
	}
	addr := conn.LocalAddr().(*net.UDPAddr)
	a.ports[addr.Port] = conn
	return &restrictedAllocation{UDPConn: conn, owner: a, port: addr.Port}, addr, nil
}

func (a *allocationPorts) close() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.closed = true
	for _, conn := range a.ports {
		_ = conn.Close()
	}
	clear(a.ports)
}

type restrictedAllocation struct {
	*net.UDPConn
	owner *allocationPorts
	port  int
}

func (r *restrictedAllocation) permits(addr net.Addr) bool {
	peer, ok := addr.(*net.UDPAddr)
	if !ok || !r.owner.ip.Equal(peer.IP) || peer.Port == r.port {
		return false
	}
	r.owner.mu.Lock()
	defer r.owner.mu.Unlock()
	return r.owner.ports[peer.Port] != nil
}

func (r *restrictedAllocation) WriteTo(data []byte, address net.Addr) (int, error) {
	if !r.permits(address) {
		return 0, errUnownedPeer
	}
	return r.UDPConn.WriteTo(data, address)
}

func (r *restrictedAllocation) ReadFrom(data []byte) (int, net.Addr, error) {
	for {
		n, addr, err := r.UDPConn.ReadFrom(data)
		if err != nil || r.permits(addr) {
			return n, addr, err
		}
	}
}

func (r *restrictedAllocation) Close() error {
	r.owner.mu.Lock()
	defer r.owner.mu.Unlock()
	err := r.UDPConn.Close()
	delete(r.owner.ports, r.port)
	return err
}
