package models

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"time"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/codes"
	"go.opentelemetry.io/otel/propagation"
	"go.opentelemetry.io/otel/trace"
)

var clienteEnlaces *http.Client

func getEnlacesURL() string {
	if v := os.Getenv("ENLACES_URL"); v != "" {
		return v
	}
	return "https://enlaces:8080"
}

func loadClientTLSConfig() (*tls.Config, error) {
	pemServerCA, err := os.ReadFile("/etc/ssl/certs/mtls-client/ca.crt")
	if err != nil {
		return nil, err
	}
	certPool := x509.NewCertPool()
	if !certPool.AppendCertsFromPEM(pemServerCA) {
		return nil, fmt.Errorf("failed to add server CA certificate")
	}

	clientCert, err := tls.LoadX509KeyPair("/etc/ssl/certs/mtls-client/tls.crt", "/etc/ssl/certs/mtls-client/tls.key")
	if err != nil {
		return nil, err
	}

	return &tls.Config{
		Certificates: []tls.Certificate{clientCert},
		RootCAs:      certPool,
		ServerName:   "enlaces", // Matches SAN in Server Cert
		MinVersion:   tls.VersionTLS13,
	}, nil
}

func InitClienteEnlaces() {
	if os.Getenv("MTLS") != "true" {
		return
	}

	config, err := loadClientTLSConfig()
	if err != nil {
		log.Fatalf("Failed to load client TLS credentials: %v", err)
	}

	clienteEnlaces = &http.Client{
		Transport: &http.Transport{TLSClientConfig: config},
		Timeout:   5 * time.Second,
	}
}

func get_enlaces_http(ctx context.Context) ([]Enlace_paquetes, error) {
	ctx, span := otel.Tracer("mpt").Start(ctx, "GET enlaces", trace.WithSpanKind(trace.SpanKindClient))
	defer span.End()

	req, err_req := http.NewRequestWithContext(ctx, http.MethodGet, getEnlacesURL()+"/enlaces", nil)
	if err_req != nil {
		return nil, err_req
	}
	otel.GetTextMapPropagator().Inject(ctx, propagation.HeaderCarrier(req.Header))

	resp, err_enl_env := clienteEnlaces.Do(req)
	if err_enl_env != nil {
		span.SetStatus(codes.Error, err_enl_env.Error())
		return nil, err_enl_env
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		span.SetStatus(codes.Error, resp.Status)
		return nil, fmt.Errorf("enlaces respondio %d", resp.StatusCode)
	}

	var lista_enlaces []struct {
		Origen  int `json:"nodo_origen_id"`
		Destino int `json:"nodo_destino_id"`
	}
	if err_dec := json.NewDecoder(resp.Body).Decode(&lista_enlaces); err_dec != nil {
		return nil, err_dec
	}

	var enlaces []Enlace_paquetes
	for _, e_ag := range lista_enlaces {
		enlaces = append(enlaces, Enlace_paquetes{Origen: e_ag.Origen, Destino: e_ag.Destino})
	}
	return enlaces, nil
}
