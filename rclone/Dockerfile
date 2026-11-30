FROM rclone/rclone:latest

RUN apk add --no-cache bash inotify-tools

ENV RCLONE_CONFIG=/config/rclone/rclone.conf

COPY worker.sh /usr/local/bin/worker.sh
RUN chmod +x /usr/local/bin/worker.sh

ENTRYPOINT ["/usr/local/bin/worker.sh"]
