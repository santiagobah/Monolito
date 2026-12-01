package main

import (
	"context"
	"log"
	"net/http"
	"os"
	"strconv"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/codes"
	"go.opentelemetry.io/otel/exporters/otlp/otlptrace/otlptracehttp"
	"go.opentelemetry.io/otel/propagation"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/trace"
)

var peticiones_total = prometheus.NewCounterVec(prometheus.CounterOpts{
	Name: "http_requests_total",
	Help: "Total de peticiones HTTP",
}, []string{"ruta", "metodo", "codigo"})

var peticiones_duracion = prometheus.NewHistogramVec(prometheus.HistogramOpts{
	Name:    "http_request_duration_seconds",
	Help:    "Duracion de las peticiones HTTP en segundos",
	Buckets: prometheus.DefBuckets,
}, []string{"ruta", "metodo"})

type statusWriter struct {
	http.ResponseWriter
	codigo int
}

func (s *statusWriter) WriteHeader(codigo int) {
	s.codigo = codigo
	s.ResponseWriter.WriteHeader(codigo)
}

func initMetrics() {
	prometheus.MustRegister(peticiones_total, peticiones_duracion)
}

func initTracing() func(context.Context) error {
	if os.Getenv("OTEL_EXPORTER_OTLP_ENDPOINT") == "" {
		return func(context.Context) error { return nil }
	}

	exporter, err := otlptracehttp.New(context.Background())
	if err != nil {
		log.Printf("tracing desactivado: %v", err)
		return func(context.Context) error { return nil }
	}

	provider := sdktrace.NewTracerProvider(sdktrace.WithBatcher(exporter))
	otel.SetTracerProvider(provider)
	otel.SetTextMapPropagator(propagation.TraceContext{})

	return provider.Shutdown
}

func instrument(ruta string, next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		inicio := time.Now()

		ctx := otel.GetTextMapPropagator().Extract(r.Context(), propagation.HeaderCarrier(r.Header))
		ctx, span := otel.Tracer("mpt").Start(ctx, r.Method+" "+ruta, trace.WithSpanKind(trace.SpanKindServer))
		defer span.End()

		sw := &statusWriter{ResponseWriter: w, codigo: http.StatusOK}
		next(sw, r.WithContext(ctx))

		duracion := time.Since(inicio)
		peticiones_total.WithLabelValues(ruta, r.Method, strconv.Itoa(sw.codigo)).Inc()
		peticiones_duracion.WithLabelValues(ruta, r.Method).Observe(duracion.Seconds())

		span.SetAttributes(
			attribute.String("http.method", r.Method),
			attribute.String("http.route", ruta),
			attribute.Int("http.status_code", sw.codigo),
		)
		if sw.codigo >= 500 {
			span.SetStatus(codes.Error, http.StatusText(sw.codigo))
		}

		log.Printf("peticion metodo=%s ruta=%s codigo=%d duracion=%dms trace_id=%s",
			r.Method, ruta, sw.codigo, duracion.Milliseconds(), span.SpanContext().TraceID().String())
	}
}
