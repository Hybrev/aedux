//go:build !darwin && !windows

package main

import (
	"errors"
	"net"
	"syscall"
)

func tetherSocket(_ int, _ bool) net.ListenConfig {
	return net.ListenConfig{Control: func(_, _ string, _ syscall.RawConn) error {
		return errors.New("USB networking is supported on macOS and Windows")
	}}
}
