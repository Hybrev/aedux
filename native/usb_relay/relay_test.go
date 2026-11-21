package main

import (
	"context"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/pion/turn/v4"
)

func clientAllocation(t *testing.T, key iceCredential, server string) net.PacketConn {
	t.Helper()
	socket, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = socket.Close() })
	client, err := turn.NewClient(&turn.ClientConfig{
		Conn: socket, TURNServerAddr: server, Username: key.Username, Password: key.Password,
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(client.Close)
	if err := client.Listen(); err != nil {
		t.Fatal(err)
	}
	allocation, err := client.Allocate()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = allocation.Close() })
	return allocation
}

func TestRelayConnectsItsAllocationsAndBlocksOtherPorts(t *testing.T) {
	result, err := startRelay(context.Background(), net.IPv4(127, 0, 0, 1), 0, net.ListenConfig{})
	if err != nil {
		t.Fatal(err)
	}
	defer result.close()

	host := clientAllocation(t, result.host, result.serverAddr(true))
	receiver := clientAllocation(t, result.receiver, result.serverAddr(false))
	_ = host.SetDeadline(time.Now().Add(2 * time.Second))
	_ = receiver.SetDeadline(time.Now().Add(2 * time.Second))

	// Exchange both ways so each allocation admits the other's IP.
	if _, err := receiver.WriteTo([]byte("permission"), host.LocalAddr()); err != nil {
		t.Fatal(err)
	}
	if _, err := host.WriteTo([]byte("video"), receiver.LocalAddr()); err != nil {
		t.Fatal(err)
	}
	have := make([]byte, 32)
	n, _, err := receiver.ReadFrom(have)
	if err != nil || string(have[:n]) != "video" {
		t.Fatalf("wanted relayed video, got %q, %v", have[:n], err)
	}

	unowned, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer unowned.Close()
	_ = unowned.SetReadDeadline(time.Now().Add(150 * time.Millisecond))
	if _, err := host.WriteTo([]byte("blocked"), unowned.LocalAddr()); err != nil {
		t.Fatal(err)
	}
	if _, _, err := unowned.ReadFrom(have); err == nil {
		t.Fatal("TURN forwarded a packet to an unrelated port")
	}
}

func (r *relay) serverAddr(host bool) string {
	url := r.receiver.URL
	if host {
		url = r.host.URL
	}
	return url[len("turn:") : len(url)-len("?transport=udp")]
}

func TestTLSForwardingPreservesPinnedServerIdentity(t *testing.T) {
	backend := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte("paired host"))
	}))
	defer backend.Close()
	frontend, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer frontend.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go forwardTLS(ctx, frontend, backend.Listener.Addr().String())

	transport := backend.Client().Transport.(*http.Transport).Clone()
	transport.DialContext = func(ctx context.Context, network, _ string) (net.Conn, error) {
		var dialer net.Dialer
		return dialer.DialContext(ctx, network, frontend.Addr().String())
	}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, Timeout: time.Second}
	response, err := client.Get(backend.URL)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(response.Body)
	if err != nil || string(body) != "paired host" {
		t.Fatalf("unexpected TLS response %q, %v", body, err)
	}
}
