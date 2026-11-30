FROM nginx:alpine

RUN apk add --no-cache --virtual .build-deps curl unzip \
    && TAG=$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/mayswind/AriaNg/releases/latest | awk -F/ '{print $NF}') \
    && VER="${TAG#v}" \
    && test -n "$VER" \
    && curl -fsSL "https://github.com/mayswind/AriaNg/releases/download/${TAG}/AriaNg-${VER}.zip" -o /tmp/ariang.zip \
    && rm -rf /usr/share/nginx/html/* \
    && unzip -o /tmp/ariang.zip -d /usr/share/nginx/html \
    && rm -f /tmp/ariang.zip \
    && apk del .build-deps
