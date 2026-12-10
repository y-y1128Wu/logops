FROM nginx:1.27-alpine
RUN apk add --no-cache tzdata && mkdir -p /data/logs && chown -R nginx:nginx /data/logs
COPY conf/nginx.conf /etc/nginx/nginx.conf
USER nginx
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --retries=3 CMD wget -qO- http://127.0.0.1:8080/healthz || exit 1
