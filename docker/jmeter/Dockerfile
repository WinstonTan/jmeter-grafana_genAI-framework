FROM eclipse-temurin:21-jre

ENV JMETER_HOME=/opt/apache-jmeter
ENV PATH=${JMETER_HOME}/bin:${PATH}

# Copy JMeter and plugins from local Homebrew install (avoids network issues)
COPY jmeter/ ${JMETER_HOME}/

WORKDIR /test
