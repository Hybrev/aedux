package main

import (
	"math/bits"
	"net"
	"syscall"

	"golang.org/x/sys/windows"
)

const (
	ipIfList    = 28
	ipAddIfList = 29
	ipUnicastIf = 31
)

func tetherSocket(index int, udp bool) net.ListenConfig {
	return net.ListenConfig{Control: func(_, _ string, conn syscall.RawConn) error {
		var bindErr error
		if err := conn.Control(func(fd uintptr) {
			socket := windows.Handle(fd)
			bindErr = windows.SetsockoptInt(socket, windows.IPPROTO_IP, ipUnicastIf,
				int(bits.ReverseBytes32(uint32(index))))
			if bindErr != nil || !udp {
				return
			}
			bindErr = windows.SetsockoptInt(socket, windows.IPPROTO_IP, ipIfList, 1)
			if bindErr == nil {
				bindErr = windows.SetsockoptInt(socket, windows.IPPROTO_IP, ipAddIfList, index)
			}
		}); err != nil {
			return err
		}
		return bindErr
	}}
}
