package main

import (
	"bufio"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"
)

// ftpServer is the part of FTP the CLI and curl use. Like the podcast server
// it refuses logins without TLS.
type ftpServer struct {
	root        string
	certificate tls.Certificate
}

func (s *ftpServer) serve(listener net.Listener) {
	for {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		go (&ftpSession{server: s, conn: conn, in: bufio.NewReader(conn), dir: "/"}).run()
	}
}

func (s *ftpServer) tlsConfig() *tls.Config {
	return &tls.Config{Certificates: []tls.Certificate{s.certificate}, MinVersion: tls.VersionTLS12}
}

type ftpSession struct {
	server   *ftpServer
	conn     net.Conn
	in       *bufio.Reader
	dir      string
	secure   bool
	user     string
	loggedIn bool
	passive  net.Listener
}

func (s *ftpSession) reply(format string, args ...any) {
	fmt.Fprintf(s.conn, format+"\r\n", args...)
}

func (s *ftpSession) run() {
	defer func() {
		if s.passive != nil {
			_ = s.passive.Close()
		}
		_ = s.conn.Close()
	}()
	s.reply("220 Podflow simulation")
	for {
		line, err := s.in.ReadString('\n')
		if err != nil {
			return
		}
		command, arg, _ := strings.Cut(strings.TrimRight(line, "\r\n"), " ")
		if !s.handle(strings.ToUpper(command), arg) {
			return
		}
	}
}

// local maps an FTP path to the disk; cleaning it as absolute keeps it inside the root.
func (s *ftpSession) local(name string) (string, string) {
	if !strings.HasPrefix(name, "/") {
		name = s.dir + "/" + name
	}
	clean := path.Clean("/" + name)
	return clean, filepath.Join(s.server.root, filepath.FromSlash(clean))
}

// handle answers one command and reports whether the session goes on.
func (s *ftpSession) handle(command, arg string) bool {
	switch command {
	case "AUTH":
		s.reply("234 TLS")
		secured := tls.Server(s.conn, s.server.tlsConfig())
		if secured.Handshake() != nil {
			return false
		}
		s.conn, s.in, s.secure = secured, bufio.NewReader(secured), true
	case "FEAT":
		s.reply("211-Features\r\n UTF8\r\n EPSV\r\n SIZE\r\n211 End")
	case "USER":
		if !s.secure {
			s.reply("550 SSL/TLS required on the control channel")
			return true
		}
		s.user = arg
		s.reply("331 Password")
	case "PASS":
		s.loggedIn = s.user == ftpUser && arg == ftpPwd
		if !s.loggedIn {
			s.reply("530 Login incorrect.")
			return true
		}
		s.reply("230 Logged in")
	case "QUIT":
		s.reply("221 Bye")
		return false
	default:
		if !s.loggedIn {
			s.reply("530 Please login with USER and PASS")
			return true
		}
		s.handleFiles(command, arg)
	}
	return true
}

func (s *ftpSession) handleFiles(command, arg string) {
	remote, local := s.local(arg)
	done := func(err error, ok string) {
		if err != nil {
			s.reply("550 %s: failed", arg)
			return
		}
		s.reply("%s", ok)
	}
	switch command {
	case "TYPE", "OPTS", "PBSZ", "PROT", "NOOP":
		s.reply("200 OK")
	case "PWD":
		s.reply("257 %q", s.dir)
	case "CWD":
		info, err := os.Stat(local)
		if err != nil || !info.IsDir() {
			s.reply("550 No such directory")
			return
		}
		s.dir = remote
		s.reply("250 OK")
	case "MKD":
		done(os.Mkdir(local, 0o750), fmt.Sprintf("257 %q created", remote))
	case "DELE", "RMD":
		done(os.Remove(local), "250 Deleted")
	case "SIZE":
		info, err := os.Stat(local)
		if err != nil {
			s.reply("550 No such file")
			return
		}
		s.reply("213 %d", info.Size())
	case "EPSV":
		if s.passive != nil {
			_ = s.passive.Close()
		}
		listener, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			s.reply("425 No data connection")
			return
		}
		s.passive = listener
		s.reply("229 Entering Extended Passive Mode (|||%d|)", listener.Addr().(*net.TCPAddr).Port)
	case "STOR":
		s.transfer(func(data net.Conn) error {
			file, err := os.Create(local)
			if err != nil {
				return err
			}
			defer file.Close()
			_, err = io.Copy(file, data)
			return err
		})
	case "RETR":
		s.transfer(func(data net.Conn) error {
			content, err := os.ReadFile(local)
			if err != nil {
				return err
			}
			_, err = data.Write(content)
			return err
		})
	case "NLST", "LIST":
		_, dir := s.local("")
		s.transfer(func(data net.Conn) error {
			entries, err := os.ReadDir(dir)
			for _, entry := range entries {
				fmt.Fprintf(data, "%s\r\n", entry.Name())
			}
			return err
		})
	default:
		s.reply("502 Not implemented")
	}
}

func (s *ftpSession) transfer(copyData func(net.Conn) error) {
	if s.passive == nil {
		s.reply("425 Use EPSV first")
		return
	}
	s.reply("150 Opening data connection")
	raw, err := s.passive.Accept()
	_ = s.passive.Close()
	s.passive = nil
	if err != nil {
		s.reply("425 No data connection")
		return
	}
	data := tls.Server(raw, s.server.tlsConfig())
	err = copyData(data)
	_ = data.Close()
	if err != nil {
		s.reply("550 Transfer failed")
		return
	}
	s.reply("226 Transfer complete")
}

// selfSigned makes a certificate for 127.0.0.1 and writes it for the clients to trust.
func selfSigned(dir string) (tls.Certificate, string, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return tls.Certificate{}, "", err
	}
	template := &x509.Certificate{
		SerialNumber: big.NewInt(time.Now().UnixNano()),
		Subject:      pkix.Name{CommonName: "Podflow simulation"},
		NotBefore:    time.Now().Add(-time.Hour), NotAfter: time.Now().Add(30 * 24 * time.Hour),
		KeyUsage:    x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign,
		ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IsCA:        true, BasicConstraintsValid: true,
		IPAddresses: []net.IP{net.IPv4(127, 0, 0, 1)},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		return tls.Certificate{}, "", err
	}
	file := filepath.Join(dir, "ca.pem")
	err = os.WriteFile(file, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o600)
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, file, err
}
