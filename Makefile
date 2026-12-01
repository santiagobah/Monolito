build_nodos:
	minikube image build -t mpt-nodos:latest p1_backend_nodos
build_enlaces:
	minikube image build -t mpt-enlaces:latest p2_backend_enlaces
build_envios:
	minikube image build -t mpt-envios:latest p3_backend_envio
build_frontend:
	minikube image build -t mpt-frontend:latest frontend
build_all: build_nodos build_enlaces build_envios build_frontend
start_minikube:
	minikube status >/dev/null 2>&1 || minikube start --memory=6144 --cpus=4
deploy: start_minikube
	bash k8s/kubernetes_flow.sh
forward:
	trap 'kill 0' INT TERM; kubectl -n ingress-nginx port-forward svc/ingress-nginx-controller 8080:80 & kubectl port-forward svc/grafana 3001:3000 & kubectl port-forward svc/jaeger 16686:16686 & wait
run: deploy
	@echo "App: http://localhost:8080  Grafana: http://localhost:3001  Jaeger: http://localhost:16686"
	$(MAKE) forward
