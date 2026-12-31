// Command sim stands in for every outside service of an episode, so one can be
// prepared, published and changed without touching the real ones: Auphonic
// (with YouTube behind it), WordPress with Podlove, and the podcast server's
// FTP. It keeps what it is sent and shows it at / (pages) and /sim/state (JSON).
//
// Usage: sim <dir>. It listens on free local ports and writes <dir>/services.env
// once it is ready. Start it through run.sh.
package main

import (
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

// Logins the services accept. Not secrets: they only work here.
const (
	auphonicUser = "sim"
	auphonicPwd  = "sim-auphonic"
	ftpUser      = "sim"
	ftpPwd       = "sim-ftp"
	wpKey        = "c2ltOnNpbQ=="
)

func main() {
	if len(os.Args) != 2 {
		log.Fatal("usage: sim <dir>")
	}
	if err := serve(os.Args[1]); err != nil {
		log.Fatal(err)
	}
}

func serve(dir string) error {
	ftpRoot := filepath.Join(dir, "ftp")
	if err := os.MkdirAll(ftpRoot, 0o750); err != nil {
		return err
	}
	certificate, caFile, err := selfSigned(dir)
	if err != nil {
		return err
	}
	ftpListener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return err
	}
	webListener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return err
	}
	base := "http://" + webListener.Addr().String()
	go (&ftpServer{root: ftpRoot, certificate: certificate}).serve(ftpListener)

	env := fmt.Sprintf(`PODFLOW_SITE=%[1]s
AUPHONIC_BASE=%[1]s
AUPHONIC_POLL_SECONDS=1
AUPHONIC_PRESET=sim-preset
AUPHONIC_USER=%[2]s
AUPHONIC_PWD=%[3]s
WP_KEY=%[4]s
FTP_USER=%[5]s
FTP_PWD=%[6]s
PODFLOW_SIM_FTP_PORT=%[7]d
PODFLOW_FTP_CA_FILE=%[8]s
CURL_CA_BUNDLE=%[8]s
`, base, auphonicUser, auphonicPwd, wpKey, ftpUser, ftpPwd, ftpListener.Addr().(*net.TCPAddr).Port, caFile)
	// Renamed into place: run.sh waits for the file and must not read half of it.
	envFile := filepath.Join(dir, "services.env")
	if err := os.WriteFile(envFile+".tmp", []byte(env), 0o600); err != nil {
		return err
	}
	if err := os.Rename(envFile+".tmp", envFile); err != nil {
		return err
	}
	server := &http.Server{Handler: newWeb(base, ftpRoot), ReadHeaderTimeout: 10 * time.Second}
	return server.Serve(webListener)
}
