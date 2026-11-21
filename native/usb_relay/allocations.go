package main

import (
	"errors"
	"net"
	"strings"
	"sync"
)

var errUnownedPeer = errors.New("TURN peer is not another allocation on this relay")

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
