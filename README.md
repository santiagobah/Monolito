Mini Packet Tracer: Simulador de Red

Introducción

En este documento se describe el sistema que armé para el proyecto final, un simulador de red parecido a Packet Tracer pero basado en formularios, en donde se pueden agregar nodos (routers, switches, servers y endpoints), conectarlos entre sí y mandar un paquete de un nodo a otro para ver la ruta que sigue. Lo que se pedía para esta última 0entrega era que el sistema corriera dentro de un cluster de Kubernetes con tres microservicios de tres réplicas cada uno, comunicación segura por mTLS y los tres pilares de la observabilidad, y desde mi punto de vista lo más interesante fue ver cómo una aplicación que ya tenía hecha cambia bastante cuando la tienes que pensar como piezas que se hablan entre sí por red y no como un solo programa.

Descripción general

El sistema se divide en un frontend, tres microservicios hechos en Go, una base de datos PostgreSQL y un conjunto de herramientas para observar lo que pasa por dentro. Todo se despliega en minikube, en el namespace default, y la única entrada desde afuera es un Ingress de NGINX que reparte las peticiones según la ruta: lo que llega a “/” se va al frontend, y lo que llega a “/nodos”, “/enlaces” o “/envios” se va al servicio que le corresponde. Cada microservicio sigue el mismo patrón MVC de las fases anteriores, con sus carpetas de models, views y controllers, y para el servidor solo se usa net/http y el driver pq para hablar con Postgres, sin ningún framework de por medio.

Componentes

Frontend

Es una aplicación con el framework de React que corre en un contenedor con el servidor de desarrollo de react-scripts en el puerto 3000. Tiene cuatro secciones: crear nodo, ver los nodos registrados, conectar dos nodos y enviar un paquete. Todas las peticiones las hace con rutas relativas, por eso no necesita saber en dónde viven los servicios, de eso se encarga el Ingress.

Servicio “nodos”

Guarda y regresa los nodos de la red, cada uno con su nombre, su tipo y una IP opcional. Responde en el puerto 8080 y escribe en la tabla nodos.

Servicio “enlaces”

Guarda las conexiones entre dos nodos (id de origen y de destino) en la tabla enlaces y las regresa cuando se le piden.

Servicio “envios”

Es el que tiene más lógica. Cuando recibe un origen y un destino le pide la lista de enlaces al servicio “enlaces”, arma el grafo y busca el camino más corto con una búsqueda en anchura (BFS), y si existe una ruta la guarda en la tabla logs_paquetes y la regresa con el formato 1->2->3. Si no hay camino responde con un error 400. Aquí se conserva el sync.Mutex de la fase de concurrencia, que bloquea la parte en donde se escribe el log del paquete para que dos envíos al mismo tiempo no se pisen.

Cada uno de estos tres corre con tres réplicas (un Deployment que crea un ReplicaSet de tres pods) y un Service de tipo ClusterIP que reparte las peticiones entre ellas.

Base de datos

PostgreSQL desplegado con usuario y contraseña en un Secret y el script de creación de las tablas (nodos, enlaces y logs_paquetes) montado desde un ConfigMap, que Postgres ejecuta solo la primera vez que arranca. Los tres servicios se conectan a la base “minipackettracerdb” a través del Service llamado db.

Kafka

Los tres servicios ya traen la parte de eventos con Apache Kafka: crean los topics nodos.created, enlaces.created y envios.created con tres particiones, publican un mensaje cada vez que se crea un registro y tienen un consumidor que lo lee. Sin embargo, en el cluster actual no desplegué kafka:9092, entonces esa parte todavía no funciona y los servicios solo dejan en sus logs que no pudieron conectarse. No afecta al resto del sistema, pero es algo que me falta terminar.

Comunicación segura (mTLS)

Para la comunicación segura utilicé el mismo esquema del laboratorio de Kubernetes de clase. El script certs.sh crea una autoridad certificadora propia, un certificado para los servidores (con los nombres nodos, enlaces y envios en los SAN, tanto cortos como con terminación .svc.cluster.local) y otro para los clientes, y con ellos se crean dos Secrets, mpt-server-secret y mpt-client-secret, que se montan dentro de los pods como archivos. Los tres servicios escuchan en HTTPS y rechazan cualquier conexión que no traiga un certificado firmado por esa autoridad, y presentan el certificado de cliente tres piezas: el servicio “envios” cuando consulta a “enlaces”, el Ingress cuando manda cada petición al servicio (con las anotaciones proxy-ssl de NGINX) y Prometheus cuando recolecta las métricas. Al hacer pruebas, una conexión sin certificado, con un certificado de otra autoridad o con HTTP normal es rechazada por el servicio. Lo que sí me costó entender fue que Kubernetes no puede hacer los health checks con HTTP normal si el servidor exige certificado de cliente, así que las probes de los pods las dejé como revisiones del puerto TCP.

Endpoints

Servicio	Método	Ruta	Descripción
nodos	GET	/nodos	Regresa la lista de nodos
nodos	POST	/nodos	Crea un nodo (name, type, ip)
enlaces	GET	/enlaces	Regresa la lista de enlaces
enlaces	POST	/enlaces	Crea un enlace (nodo_origen_id, nodo_destino_id)
envios	POST	/envios	Envía un paquete (origen, destino) y regresa id y ruta
los tres	GET	/metrics	Métricas para Prometheus, solo con certificado de cliente

Observabilidad

Para los tres pilares agregué métricas, logs y trazas. En las métricas, cada servicio expone /metrics con un contador de peticiones (http_requests_total, por ruta, método y código) y un histograma de duración (http_request_duration_seconds), y Prometheus los recolecta cada 15 segundos descubriendo los pods por su etiqueta, así que si se levanta una réplica nueva la encuentra sola. En los logs, cada petición queda escrita en la salida estándar del pod con método, ruta, código, duración y un trace_id, Alloy lee los logs de los pods a través de la API de Kubernetes y los manda a Loki con las etiquetas app y pod. En las trazas, con OpenTelemetry cada petición abre un span y cuando “envios” llama a “enlaces” el identificador de la traza viaja en el encabezado traceparent, de manera que en Jaeger se ve una sola traza con los dos servicios. Grafana junta las tres cosas, trae precargados los tres orígenes de datos y un tablero llamado “Simulador de Red” con las peticiones por segundo, la latencia p95, las respuestas por código y los logs, y como el trace_id está en cada línea de log se puede saltar desde un log hasta su traza en Jaeger.

Despliegue y ejecución

Se necesita tener instalados Docker, minikube, kubectl, make y openssl. Con la terminal en la carpeta del proyecto solo hay que correr un “make run”, que arranca minikube si está apagado, activa el Ingress, genera los certificados la primera vez, crea los Secrets, construye las imágenes dentro de minikube (mpt-nodos, mpt-enlaces, mpt-envios y mpt-frontend), aplica todos los archivos de la carpeta k8s y espera a que los servicios estén listos. Al final deja abiertos la aplicación en localhost:8080, Grafana en localhost:3001 y Jaeger en localhost:16686. Las imágenes se construyen con Dockerfilesy los manifiestos usan imagePullPolicy Never para tomar las imágenes locales.

Diagrama de componentes

Diagrama 1. Aplicación

Diagrama 2. Observabilidad

En el primer diagrama se ve el camino de una petición: entra por el Ingress, se reparte según la ruta y los servicios llegan a la base de datos, con la única comunicación directa entre servicios que es la de “envios” hacia “enlaces” por mTLS. En el segundo se ve cómo Prometheus y Alloy leen lo que producen los servicios, cómo estos mandan sus trazas a Jaeger y cómo Grafana consulta a las tres herramientas.

Conclusiones

Sin duda alguna esta fue de las entregas que más trabajo me costó, sobre todo porque cada pieza nueva que agregaba afectaba a las demás: al activar el mTLS dejaron de servir las probes de los pods, y el Ingress de la versión anterior chocó con los nuevos porque usaban las mismas rutas. Lo bueno es que ya con todo funcionando se puede seguir una petición completa desde que entra hasta que llega a la base de datos, y eso en el proyecto anterior no se podía hacer.

En definitiva, considero que lo mejor del sistema es que ahora cada servicio se puede escalar por separado y que cualquier problema se puede rastrear con las métricas, los logs y las trazas. Para finalizar, quiero destacar el hecho de que lo que queda pendiente es el broker de Kafka y el mTLS hacia la base de datos, que por ahora sigue con una conexión normal.

Bibliografía

* Go. (s. f.). Documentation. Recuperado el 30 de noviembre de 2026, de https://go.dev/doc/
* Grafana Labs. (s. f.). Grafana Alloy documentation. Recuperado el 30 de noviembre de 2026, de https://grafana.com/docs/alloy/latest/
* Grafana Labs. (s. f.). Grafana Loki documentation. Recuperado el 30 de noviembre de 2026, de https://grafana.com/docs/loki/latest/
* Jaeger. (s. f.). Jaeger documentation. Recuperado el 30 de noviembre de 2026, de https://www.jaegertracing.io/docs/
* Kubernetes. (s. f.). Documentation. Recuperado el 30 de noviembre de 2026, de https://kubernetes.io/docs/
* Kubernetes. (s. f.). Ingress-NGINX Controller. Recuperado el 30 de noviembre de 2026, de https://kubernetes.github.io/ingress-nginx/
* OpenTelemetry. (s. f.). Go. Recuperado el 30 de noviembre de 2026, de https://opentelemetry.io/docs/languages/go/
* Prometheus. (s. f.). Documentation. Recuperado el 30 de noviembre de 2026, de https://prometheus.io/docs/
