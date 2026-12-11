# Clean Ubuntu desktop-like environment to smoke-test Bonita Studio on Linux.
# Studio is a GTK (Eclipse) app: it needs a display, so we run a virtual one (Xvfb).
FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      xvfb xauth x11-utils imagemagick \
      libgtk-3-0 libwebkit2gtk-4.0-37 libxtst6 libxi6 \
      dbus-x11 at-spi2-core fonts-dejavu-core ca-certificates curl procps net-tools \
    && rm -rf /var/lib/apt/lists/*

# Non-root user, like a real desktop user.
RUN useradd -m -s /bin/bash tester
USER tester
WORKDIR /home/tester

# Fake browser (see fake-browser.sh). Installed under the names Eclipse looks for.
USER root
COPY fake-browser.sh /usr/local/bin/fake-browser
RUN for b in firefox xdg-open x-www-browser google-chrome; do ln -s /usr/local/bin/fake-browser /usr/local/bin/$b; ln -s /usr/local/bin/fake-browser /usr/bin/$b; done
USER tester

# WebKitGTK (Studio's embedded browser) cannot use its bubblewrap sandbox inside
# an unprivileged container. Acceptable for a disposable test container only.
ENV WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1 \
    WEBKIT_FORCE_SANDBOX=0 \
    WEBKIT_DISABLE_COMPOSITING_MODE=1
