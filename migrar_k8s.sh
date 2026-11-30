#!/usr/bin/env bash
set -euo pipefail

# 1. Verificar que estamos en la raíz del proyecto
for dir in p1_backend_nodos p2_backend_enlaces p3_backend_envio frontend; do
  if [ ! -d "$dir" ]; then
    echo "Error: no se encontró '$dir'. Ejecuta este comando desde la raíz del proyecto."
    exit 1
  fi
done

echo "==> [1/6] Eliminando infraestructura obsoleta para Kubernetes..."
rm -rf loadbalancer middleware nginx grpc_protobuf_implementation

echo "==> [2/6] Aplicando parches al código (Frontend y Backends Go)..."
python3 - << 'PYEOF'
import os, re

# 2a. Cambiar API_URL a rutas relativas en frontend/src/App.js
app_js = "frontend/src/App.js"
if os.path.isfile(app_js):
    with open(app_js, "r", encoding="utf-8") as f:
        content = f.read()
    content = re.sub(r"['\"]http://localhost:8000['\"]", "''", content)
    with open(app_js, "w", encoding="utf-8") as f:
        f.write(content)
    print("  - Actualizado:", app_js)

# 2b. Desactivar llamadas a Consul en main.go sin romper imports de Go
consul_pattern = re.compile(
    r"(func\s+(?:registerWithConsul|deregisterFromConsul)\s*\([^)]*\)\s*([^{]*)\{)(?!\s*if true \{ return)"
)

def bypass_consul(match):
    header, ret_part = match.group(1), match.group(2).strip()
    if "string" in ret_part and "error" in ret_part:
        stmt = 'return "", nil'
    elif "error" in ret_part:
        stmt = "return nil"
    elif "string" in ret_part:
        stmt = 'return ""'
    elif "bool" in ret_part:
        stmt = "return true"
    else:
        stmt = "return"
    return f"{header}\n\tif true {{ {stmt} }}"

for svc in ["p1_backend_nodos", "p2_backend_enlaces", "p3_backend_envio"]:
    main_go = os.path.join(svc, "main.go")
    if os.path.isfile(main_go):
        with open(main_go, "r", encoding="utf-8") as f:
            content = f.read()
        updated = consul_pattern.sub(bypass_consul, content)
        with open(main_go, "w", encoding="utf-8") as f:
            f.write(updated)
        print("  - Consul desactivado en:", main_go)

# 2c. Asegurar return después de views.Env_error(...) en controladores
err_pattern = re.compile(r"([ \t]*)(views\.Env_error\([^\n]+\)\n)([ \t]*\})")
for ctrl in [
    "p1_backend_nodos/controllers/cont_nodo.go",
    "p2_backend_enlaces/controllers/cont_enlace.go",
]:
    if os.path.isfile(ctrl):
        with open(ctrl, "r", encoding="utf-8") as f:
            content = f.read()
        updated = err_pattern.sub(r"\1\2\1return\n\3", content)
        with open(ctrl, "w", encoding="utf-8") as f:
            f.write(updated)
        print("  - Verificado return tras Env_error en:", ctrl)
PYEOF

echo "==> [3/6] Generando manifiestos de Kubernetes en k8s/..."
mkdir -p k8s

cat << 'EOF' > k8s/01-postgres.yaml
apiVersion: v1
kind: Secret
metadata:
  name: db-secret
type: Opaque
stringData:
  POSTGRES_USER: admin
  POSTGRES_PASSWORD: admin123
  POSTGRES_DB: minipackettracerdb
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: db-init-sql
data:
  init.sql: |
    CREATE TABLE IF NOT EXISTS nodos (
        id SERIAL PRIMARY KEY,
        nombre VARCHAR(100) NOT NULL,
        tipo VARCHAR(50) NOT NULL,
        ip VARCHAR(50)
    );
    CREATE TABLE IF NOT EXISTS enlaces (
        id SERIAL PRIMARY KEY,
        nodo_origen_id INTEGER NOT NULL,
        nodo_destino_id INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS logs_paquetes (
        id SERIAL PRIMARY KEY,
        origen INTEGER NOT NULL,
        destino INTEGER NOT NULL,
        ruta TEXT,
        fecha TIMESTAMP DEFAULT NOW()
    );
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: postgres-pvc
spec:
  accessModes: ["ReadWriteOnce"]
  resources:
    requests:
      storage: 1Gi
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: db
spec:
  serviceName: db
  replicas: 1
  selector:
    matchLabels:
      app: db
  template:
    metadata:
      labels:
        app: db
    spec:
      containers:
        - name: postgres
          image: postgres:15
          ports:
            - containerPort: 5432
          env:
            - name: PGDATA
              value: /var/lib/postgresql/data/pgdata
          envFrom:
            - secretRef:
                name: db-secret
          volumeMounts:
            - name: pgdata
              mountPath: /var/lib/postgresql/data
            - name: init-script
              mountPath: /docker-entrypoint-initdb.d
          readinessProbe:
            exec:
              command: ["pg_isready", "-U", "admin", "-d", "minipackettracerdb"]
            initialDelaySeconds: 5
            periodSeconds: 5
      volumes:
        - name: pgdata
          persistentVolumeClaim:
            claimName: postgres-pvc
        - name: init-script
          configMap:
            name: db-init-sql
---
apiVersion: v1
kind: Service
metadata:
  name: db
spec:
  selector:
    app: db
  ports:
    - port: 5432
      targetPort: 5432
EOF

cat << 'EOF' > k8s/02-backends.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: nodos
spec:
  replicas: 1
  selector:
    matchLabels:
      app: nodos
  template:
    metadata:
      labels:
        app: nodos
    spec:
      initContainers:
        - name: wait-for-db
          image: busybox:1.36
          command: ["sh", "-c", "until nc -z db 5432; do sleep 2; done"]
      containers:
        - name: nodos
          image: mpt-nodos:latest
          imagePullPolicy: Never
          ports:
            - containerPort: 8080
          env:
            - name: KAFKA_BROKER
              value: "kafka:9092"
          readinessProbe:
            httpGet:
              path: /health
              port: 8080
            initialDelaySeconds: 3
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /health
              port: 8080
            initialDelaySeconds: 10
            periodSeconds: 10
---
apiVersion: v1
kind: Service
metadata:
  name: nodos
spec:
  selector:
    app: nodos
  ports:
    - port: 8080
      targetPort: 8080
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: enlaces
spec:
  replicas: 1
  selector:
    matchLabels:
      app: enlaces
  template:
    metadata:
      labels:
        app: enlaces
    spec:
      initContainers:
        - name: wait-for-db
          image: busybox:1.36
          command: ["sh", "-c", "until nc -z db 5432; do sleep 2; done"]
      containers:
        - name: enlaces
          image: mpt-enlaces:latest
          imagePullPolicy: Never
          ports:
            - containerPort: 8080
          env:
            - name: KAFKA_BROKER
              value: "kafka:9092"
          readinessProbe:
            httpGet:
              path: /health
              port: 8080
            initialDelaySeconds: 3
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /health
              port: 8080
            initialDelaySeconds: 10
            periodSeconds: 10
---
apiVersion: v1
kind: Service
metadata:
  name: enlaces
spec:
  selector:
    app: enlaces
  ports:
    - port: 8080
      targetPort: 8080
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: envios
spec:
  replicas: 2
  selector:
    matchLabels:
      app: envios
  template:
    metadata:
      labels:
        app: envios
    spec:
      initContainers:
        - name: wait-for-db
          image: busybox:1.36
          command: ["sh", "-c", "until nc -z db 5432; do sleep 2; done"]
      containers:
        - name: envios
          image: mpt-envios:latest
          imagePullPolicy: Never
          ports:
            - containerPort: 8080
          env:
            - name: KAFKA_BROKER
              value: "kafka:9092"
          readinessProbe:
            httpGet:
              path: /health
              port: 8080
            initialDelaySeconds: 3
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /health
              port: 8080
            initialDelaySeconds: 10
            periodSeconds: 10
---
apiVersion: v1
kind: Service
metadata:
  name: envios
spec:
  selector:
    app: envios
  ports:
    - port: 8080
      targetPort: 8080
EOF

cat << 'EOF' > k8s/03-frontend-ingress.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend
spec:
  replicas: 1
  selector:
    matchLabels:
      app: frontend
  template:
    metadata:
      labels:
        app: frontend
    spec:
      containers:
        - name: frontend
          image: mpt-frontend:latest
          imagePullPolicy: Never
          ports:
            - containerPort: 3000
---
apiVersion: v1
kind: Service
metadata:
  name: frontend
spec:
  selector:
    app: frontend
  ports:
    - port: 3000
      targetPort: 3000
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: minipackettracer-ingress
spec:
  ingressClassName: nginx
  rules:
    - http:
        paths:
          - path: /nodos
            pathType: Prefix
            backend:
              service:
                name: nodos
                port:
                  number: 8080
          - path: /enlaces
            pathType: Prefix
            backend:
              service:
                name: enlaces
                port:
                  number: 8080
          - path: /envios
            pathType: Prefix
            backend:
              service:
                name: envios
                port:
                  number: 8080
          - path: /
            pathType: Prefix
            backend:
              service:
                name: frontend
                port:
                  number: 3000
EOF

echo "==> [4/6] Iniciando Minikube y activando Ingress Controller..."
minikube status >/dev/null 2>&1 || minikube start
minikube addons enable ingress

echo "  - Esperando a que el controlador NGINX Ingress esté listo..."
kubectl wait --namespace ingress-nginx \
  --for=condition=ready pod \
  --selector=app.kubernetes.io/component=controller \
  --timeout=180s

echo "==> [5/6] Construyendo las 4 imágenes dentro del Docker de Minikube..."
eval "$(minikube docker-env)"
docker build -t mpt-nodos:latest ./p1_backend_nodos
docker build -t mpt-enlaces:latest ./p2_backend_enlaces
docker build -t mpt-envios:latest ./p3_backend_envio
docker build -t mpt-frontend:latest ./frontend

echo "==> [6/6] Aplicando manifiestos en Kubernetes..."
kubectl apply -f k8s/
kubectl rollout status statefulset/db --timeout=180s
kubectl rollout status deployment/nodos deployment/enlaces deployment/envios deployment/frontend --timeout=180s

echo ""
echo "Despliegue completado."
kubectl get pods,svc,ingress
echo ""
echo "Acceso en Linux: http://$(minikube ip)"
echo "Acceso en Windows/macOS: ejecuta 'minikube tunnel' en otra terminal y abre http://localhost"
