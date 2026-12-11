# Clean server-like environment to smoke-test the Bonita Tomcat bundle.
# The bundle requires one exact Java version (11 for 2023.x, 17 for later versions):
# run-tomcat.sh reads it from the bundle and passes it as JAVA_VERSION.
ARG JAVA_VERSION=17
FROM eclipse-temurin:${JAVA_VERSION}-jre-jammy

RUN apt-get update && apt-get install -y --no-install-recommends unzip curl procps postgresql-client \
    && rm -rf /var/lib/apt/lists/*

# Non-root user, like a real service account.
RUN useradd -m -s /bin/bash tester
USER tester
WORKDIR /home/tester
