# syntax=docker/dockerfile:1

# ---------- Shared PHP runtime and extensions ----------
FROM php:8.6.0-fpm-trixie AS php-base
WORKDIR /app

RUN --mount=type=bind,from=ghcr.io/php/pie:1.6.1-bin,source=/pie,target=/usr/local/bin/pie \
    apt-get update && \
    apt-get install -y --no-install-recommends \
    git curl zip unzip libpng-dev libonig-dev libxml2-dev libzip-dev libfcgi-bin libtool \
    && docker-php-ext-install pdo_mysql mbstring zip exif pcntl bcmath \
    && (pie install --no-interaction phpredis/phpredis:6.4.0RC1 || { cat /tmp/pie_make_output_*; exit 1; }) \
    && rm -rf /var/lib/apt/lists/* /root/.pie /tmp/pie_*

# ---------- Stage 1: PHP deps (Composer) ----------
FROM php-base AS php-deps
WORKDIR /app

COPY --from=composer:2 /usr/bin/composer /usr/local/bin/composer

# Copy only composer files first for cache efficiency
COPY composer.json composer.lock ./
RUN composer install --no-dev --prefer-dist --no-interaction --no-progress --optimize-autoloader --no-scripts

# Bring full app source (excluded by .dockerignore where appropriate)
COPY . .
RUN composer dump-autoload --no-dev --optimize --no-scripts --no-interaction

# ---------- Stage 2: Frontend build (Vite/Vue) ----------
FROM node:20 AS build-assets
WORKDIR /app

# Ziggy (or other vendor-driven steps) need vendor present
COPY --from=php-deps /app/vendor ./vendor

# Install frontend deps with lockfile
COPY package*.json ./
RUN npm ci

# Build assets
COPY . .
RUN npm run build

# ---------- Stage 3: Runtime (PHP-FPM) ----------
FROM php-base AS production

WORKDIR /var/www/html

# CI installs development dependencies and runs composer check in this image.
COPY --from=php-deps /usr/local/bin/composer /usr/bin/composer

# OPcache config
RUN { \
    echo "opcache.enable=1"; \
    echo "opcache.enable_cli=1"; \
    echo "opcache.validate_timestamps=0"; \
    } > /usr/local/etc/php/conf.d/opcache.ini

# php-fpm ping
RUN { \
    echo "[www]"; \
    echo "ping.path = /ping"; \
    } > /usr/local/etc/php-fpm.d/zz-ping.conf

# Copy app code and built assets
COPY --from=php-deps /app /var/www/html
COPY --from=build-assets /app/public/build /var/www/html/public/build

# Permissions for Laravel writable dirs
RUN mkdir -p storage bootstrap/cache && \
    chown -R www-data:www-data storage bootstrap/cache

EXPOSE 9000

HEALTHCHECK --interval=10s --timeout=3s --retries=10 CMD \
    SCRIPT_NAME=/ping SCRIPT_FILENAME=/ping REQUEST_URI=/ping REQUEST_METHOD=GET \
    cgi-fcgi -bind -connect 127.0.0.1:9000 | grep -q '^pong'

CMD ["php-fpm", "-F"]
