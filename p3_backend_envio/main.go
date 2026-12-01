package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"envios/controllers"
	"envios/models"

	"github.com/prometheus/client_golang/prometheus/promhttp"
)

func getEnv(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func registerWithConsul(consulAddr string) error {
	if true { return nil }
	instanceID := getEnv("INSTANCE_ID", "envios")
	payload := map[string]any{
		"ID":      instanceID,
		"Name":    "envios",
		"Address": instanceID,
		"Port":    8080,
		"Check": map[string]any{
			"HTTP":                           fmt.Sprintf("http://%s:8080/health", instanceID),
			"Interval":                       "5s",
			"Timeout":                        "2s",
			"DeregisterCriticalServiceAfter": "1m",
		},
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return err
	}

	var lastErr error
	for attempt := 1; attempt <= 10; attempt++ {
		req, err := http.NewRequest(http.MethodPut, consulAddr+"/v1/agent/service/register", bytes.NewReader(body))
		if err != nil {
			return err
		}
		req.Header.Set("Content-Type", "application/json")

		resp, err := http.DefaultClient.Do(req)
		if err == nil {
			resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				log.Printf("registered %s with Consul at %s", instanceID, consulAddr)
				return nil
			}
			lastErr = fmt.Errorf("consul returned status %d", resp.StatusCode)
		} else {
			lastErr = err
		}
		time.Sleep(time.Duration(attempt) * time.Second)
	}
	return fmt.Errorf("giving up registering with consul: %w", lastErr)
}

func deregisterFromConsul(consulAddr string) {
	if true { return }
	instanceID := getEnv("INSTANCE_ID", "envios")
	req, err := http.NewRequest(http.MethodPut, consulAddr+"/v1/agent/service/deregister/"+instanceID, nil)
	if err != nil {
		log.Printf("failed to build deregister request: %v", err)
		return
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		log.Printf("failed to deregister %s from consul: %v", instanceID, err)
		return
	}
	resp.Body.Close()
	log.Printf("deregistered %s from consul", instanceID)
}

func main() {
	initMetrics()
	shutdownTracing := initTracing()

	models.Conectar_db()
	models.InitKafka()
	models.InitClienteEnlaces()

	consulAddr := getEnv("CONSUL_HTTP_ADDR", "http://consul:8500")
	if err := registerWithConsul(consulAddr); err != nil {
		log.Printf("WARNING: %v", err)
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/envios", instrument("/envios", controllers.Handler_envios))
	mux.Handle("/metrics", promhttp.Handler())
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(200)
		w.Write([]byte("vivo y coleando"))
	})

	srv := &http.Server{Addr: ":8080", Handler: mux}
	if getEnv("MTLS", "false") == "true" {
		tlsConfig, err := loadServerTLSConfig()
		if err != nil {
			log.Fatalf("TLS setup failed: %v", err)
		}
		srv.TLSConfig = tlsConfig
		srv.ErrorLog = log.New(io.Discard, "", 0)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	go models.IniciarConsumidorKafka(ctx)

	fin := make(chan struct{})
	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		<-sigCh
		instanceID := getEnv("INSTANCE_ID", "envios")
		log.Printf("shutting down %s", instanceID)
		deregisterFromConsul(consulAddr)
		cancel()
		if models.KafkaWriter != nil {
			models.KafkaWriter.Close()
		}
		shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer shutdownCancel()
		srv.Shutdown(shutdownCtx)
		shutdownTracing(shutdownCtx)
		close(fin)
	}()

	fmt.Println("backend envios prendido en el puerto 8080")
	listen := srv.ListenAndServe
	if srv.TLSConfig != nil {
		listen = func() error { return srv.ListenAndServeTLS("", "") }
	}
	if err := listen(); err != nil && err != http.ErrServerClosed {
		log.Fatal(err)
	}
	<-fin
}
