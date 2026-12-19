FROM nginx:1.27-alpine
RUN apk add --no-cache tzdata su-exec && mkdir -p /data/logs
COPY conf/nginx.conf /etc/nginx/nginx.conf
COPY conf/entrypoint.sh /usr/local/bin/logops-entrypoint.sh
RUN chmod +x /usr/local/bin/logops-entrypoint.sh
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --retries=3 CMD wget -qO- http://127.0.0.1:8080/healthz || exit 1
ENTRYPOINT ["/usr/local/bin/logops-entrypoint.sh"]
CMD ["nginx", "-g", "daemon off;"]
