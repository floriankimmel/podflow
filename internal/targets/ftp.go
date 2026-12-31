package targets

import (
	"crypto/tls"
	"fmt"
	"io"
	"os"
	"time"

	config "github.com/floriankimmel/podflow/internal/configuration"

	"github.com/jlaffaye/ftp"
)

// dial connects with explicit TLS (AUTH TLS): the podcast server refuses
// logins without it (proftpd TLSRequired). TLS is capped at 1.2: with TLS 1.3,
// uploads larger than a few KB to proftpd abort with 426 or stall until the
// server's TimeoutStalled.
func dial(ftpConfig config.FTP) (*ftp.ServerConn, error) {
	rootCAs, err := ftpRootCAs()
	if err != nil {
		return nil, err
	}
	return ftp.Dial(ftpConfig.Host+":"+ftpConfig.Port,
		ftp.DialWithTimeout(5*time.Second),
		ftp.DialWithExplicitTLS(&tls.Config{ //nolint:gosec // G402: TLS 1.3 breaks uploads, see above
			ServerName: ftpConfig.Host,
			RootCAs:    rootCAs,
			MinVersion: tls.VersionTLS12,
			MaxVersion: tls.VersionTLS12,
		}))
}

func FtpDownload(step config.Step) error {
	ftpConfig := step.Download
	filesToDownload := ftpConfig.Files

	c, err := dial(ftpConfig)
	if err != nil {
		return err
	}

	err = c.Login(ftpConfig.Username, ftpConfig.Password)
	if err != nil {
		return err
	}

	for _, fileToDownload := range filesToDownload {
		fmt.Printf("  Downloading file %s to %s \n", fileToDownload.Source, fileToDownload.Target)
		reader, err := c.Retr(fileToDownload.Source)
		if err != nil {
			return err
		}
		defer reader.Close()
		buf, err := io.ReadAll(reader)

		if err != nil {
			return err
		}

		file, err := os.Create(fileToDownload.Target)

		if err != nil {
			return err
		}

		if _, err := file.WriteString(string(buf)); err != nil {
			return err
		}

	}

	if err := c.Quit(); err != nil {
		return err
	}

	return nil
}

func FtpUpload(step config.Step) error {
	ftpConfig := step.FTP
	filesToUpload := ftpConfig.Files

	c, err := dial(ftpConfig)
	if err != nil {
		return err
	}

	fmt.Printf("  Uploading to %s", ftpConfig.Host)
	err = c.Login(ftpConfig.Username, ftpConfig.Password)
	if err != nil {
		return err
	}

	for _, fileToUpload := range filesToUpload {
		fmt.Printf("\n  Uploading file %s to %s \n", fileToUpload.Source, fileToUpload.Target)
		file, err := os.Open(fileToUpload.Source)
		if err != nil {
			return err
		}
		fi, err := file.Stat()
		if err != nil {
			fmt.Println(err)
			return err
		}
		err = c.Stor(fileToUpload.Target, &ProgressReader{
			reader: file,
			total:  fi.Size(),
		})
		if err != nil {
			return err
		}
		file.Close()
	}
	fmt.Printf("\n")

	if err := c.Quit(); err != nil {
		return err
	}

	return nil
}

func FtpDelete(step config.Step) error {
	ftpConfig := step.FTP
	filesToDelete := ftpConfig.Delete

	c, err := dial(ftpConfig)
	if err != nil {
		return err
	}

	fmt.Printf("  Delete files from %s", ftpConfig.Host)
	err = c.Login(ftpConfig.Username, ftpConfig.Password)
	if err != nil {
		return err
	}

	for _, fileToDelete := range filesToDelete {
		fmt.Printf("\n  Deleting file %s \n", fileToDelete.Target)
		err = c.Delete(fileToDelete.Target)
		if err != nil {
			return err
		}
	}
	fmt.Printf("\n")

	if err := c.Quit(); err != nil {
		return err
	}

	return nil
}
