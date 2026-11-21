package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"net"
	"os"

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
