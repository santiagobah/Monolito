package main

import (
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"os"
)

func loadServerTLSConfig() (*tls.Config, error) {
	// 1. Load CA certificate (mounted from Secret)
	pemClientCA, err := os.ReadFile("/etc/ssl/certs/mtls/ca.crt")
	if err != nil {
		return nil, fmt.Errorf("failed to read CA cert: %w", err)
	}
	certPool := x509.NewCertPool()
	if !certPool.AppendCertsFromPEM(pemClientCA) {
		return nil, fmt.Errorf("failed to add client CA certificate")
	}

	// 2. Load Server cert & key (mounted from Secret)
	serverCert, err := tls.LoadX509KeyPair("/etc/ssl/certs/mtls/tls.crt", "/etc/ssl/certs/mtls/tls.key")
	if err != nil {
		return nil, fmt.Errorf("failed to load server key pair: %w", err)
	}

	// 3. Configure mTLS
	return &tls.Config{
		Certificates: []tls.Certificate{serverCert},
		ClientAuth:   tls.RequireAndVerifyClientCert,
		ClientCAs:    certPool,
		MinVersion:   tls.VersionTLS12,
	}, nil
}
