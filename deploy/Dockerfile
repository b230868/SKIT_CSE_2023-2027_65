# Serves a finished Flutter web build.
# Build the app first:   flutter build web --release
# Then build the image:  docker build -f deploy/Dockerfile -t prashikshan-web .
# Run it:                docker run -p 8080:80 prashikshan-web
FROM nginx:1.27-alpine
COPY deploy/nginx.conf /etc/nginx/conf.d/default.conf
COPY build/web /usr/share/nginx/html
EXPOSE 80
HEALTHCHECK --interval=30s --timeout=3s CMD wget -qO- http://localhost/ >/dev/null || exit 1
