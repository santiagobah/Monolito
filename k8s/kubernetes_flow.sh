minikube addons enable ingress

kubectl -n ingress-nginx wait --for=condition=ready pod -l app.kubernetes.io/component=controller --timeout=300s

[ -f certs/ca.crt ] || bash certs.sh

# Server secret
kubectl create secret generic mpt-server-secret \
  --from-file=tls.crt=certs/server.crt \
  --from-file=tls.key=certs/server.key \
  --from-file=ca.crt=certs/ca.crt \
  --dry-run=client -o yaml | kubectl apply -f -

# Client secret
kubectl create secret generic mpt-client-secret \
  --from-file=tls.crt=certs/client.crt \
  --from-file=tls.key=certs/client.key \
  --from-file=ca.crt=certs/ca.crt \
  --dry-run=client -o yaml | kubectl apply -f -

make build_all

kubectl rollout restart deployment/nodos deployment/enlaces deployment/envios deployment/frontend 2>/dev/null

kubectl delete ingress minipackettracer-ingress --ignore-not-found

# Apply resources
for i in 1 2 3 4 5 6; do kubectl apply -f k8s/ && break; sleep 10; done

kubectl rollout status deployment/nodos deployment/enlaces deployment/envios --timeout=300s

kubectl wait --for=condition=available deployment --all --timeout=600s

kubectl get pods
