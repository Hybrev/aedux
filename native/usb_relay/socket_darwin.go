package main

import (
	"net"
	"syscall"

	"golang.org/x/sys/unix"
)

func tetherSocket(index int, _ bool) net.ListenConfig {
	return net.ListenConfig{Control: func(_, _ string, conn syscall.RawConn) error {
		var bindErr error
		if err := conn.Control(func(fd uintptr) {
			bindErr = unix.SetsockoptInt(int(fd), unix.IPPROTO_IP, unix.IP_BOUND_IF, index)
		}); err != nil {
			return err
		}
		return bindErr
	}}
}
