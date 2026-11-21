package main

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"os"
	"strconv"
)

const usbPort = 42619

type command struct {
	Action      string `json:"action"`
	Address     string `json:"address"`
	Index       int    `json:"index"`
	BackendPort int    `json:"backendPort"`
}

type response struct {
	OK       bool           `json:"ok"`
	Host     *iceCredential `json:"host,omitempty"`
	Receiver *iceCredential `json:"receiver,omitempty"`
}

func main() {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	in := bufio.NewScanner(os.Stdin)
	out := json.NewEncoder(os.Stdout)
	if !in.Scan() {
		return
	}
	var first command
	if json.Unmarshal(in.Bytes(), &first) != nil || first.Action != "listen" {
		_ = out.Encode(response{})
		return
	}
	ip := net.ParseIP(first.Address).To4()
	if ip == nil || !ip.IsPrivate() && !ip.IsLinkLocalUnicast() ||
		first.Index <= 0 || first.BackendPort < 1 || first.BackendPort > 65535 {
		_ = out.Encode(response{})
		return
	}
	link := tetherSocket(first.Index, false)
	control, err := link.Listen(ctx, "tcp4", endpoint(ip.String(), usbPort))
	if err != nil {
		_ = out.Encode(response{})
		return
	}
	defer control.Close()
	go forwardTLS(ctx, control, endpoint("127.0.0.1", first.BackendPort))
	if out.Encode(response{OK: true}) != nil {
		return
	}
	var media *relay
	defer func() {
		if media != nil {
			media.close()
		}
	}()
	for in.Scan() {
		var next command
		if json.Unmarshal(in.Bytes(), &next) != nil {
			return
		}
		var result response
		switch next.Action {
		case "prepare":
			if media != nil {
				media.close()
			}
			media, err = startRelay(ctx, ip, usbPort, tetherSocket(first.Index, true))
			if err == nil {
				result = response{OK: true, Host: &media.host, Receiver: &media.receiver}
			}
		case "release":
			if media != nil {
				media.close()
				media = nil
			}
			result.OK = true
		default:
			return
		}
		if out.Encode(result) != nil {
			return
		}
	}
}

func endpoint(ip string, port int) string {
	return net.JoinHostPort(ip, strconv.Itoa(port))
}
