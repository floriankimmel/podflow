package targets

import (
	"crypto/x509"
	"fmt"
	"os"
)

// ftpCAFileEnv names a PEM file with one more certificate authority to trust
// for FTP, on top of the system's. The simulated FTP server needs it.
const ftpCAFileEnv = "PODFLOW_FTP_CA_FILE"

// ftpRootCAs returns nil (the system's authorities) unless ftpCAFileEnv is set.
func ftpRootCAs() (*x509.CertPool, error) {
	path := os.Getenv(ftpCAFileEnv)
	if path == "" {
		return nil, nil
	}
	pem, err := os.ReadFile(path) //nolint:gosec // G703: the caller's own environment names the file
	if err != nil {
		return nil, fmt.Errorf("%s: %w", ftpCAFileEnv, err)
	}
	pool, err := x509.SystemCertPool()
	if err != nil {
		return nil, err
	}
	if !pool.AppendCertsFromPEM(pem) {
		return nil, fmt.Errorf("%s: no certificate in %s", ftpCAFileEnv, path)
	}
	return pool, nil
}
