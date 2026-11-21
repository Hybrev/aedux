package main

import (
	"context"
	"io"
	"net"
	"time"
)

// TLS terminates in Aedux. The helper only forwards bytes.
func forwardTLS(ctx context.Context, listener net.Listener, backend string) {
	slots := make(chan struct{}, 16)
	for {
		incoming, err := listener.Accept()
		if err != nil {
			return
		}
		select {
		case slots <- struct{}{}:
			go func() {
				defer func() { <-slots }()
				defer incoming.Close()
				_ = incoming.SetDeadline(time.Now().Add(time.Minute))
				stop := context.AfterFunc(ctx, func() { incoming.Close() })
				defer stop()

				dialer := net.Dialer{Timeout: 3 * time.Second}
				upstream, err := dialer.DialContext(ctx, "tcp4", backend)
				if err != nil {
					return
				}
				defer upstream.Close()
				stopUpstream := context.AfterFunc(ctx, func() { upstream.Close() })
				defer stopUpstream()
				done := make(chan struct{})
				go func() {
					_, _ = io.Copy(upstream, incoming)
					_ = upstream.(*net.TCPConn).CloseWrite()
					close(done)
				}()
				_, _ = io.Copy(incoming, upstream)
				_ = incoming.Close()
				<-done
			}()
		default:
			incoming.Close()
		}
	}
}
