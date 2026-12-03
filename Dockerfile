ARG KEYCLOAK_VERSION=26.7.5
ARG KEYCLOAK_IMAGE=quay.io/keycloak/keycloak:${KEYCLOAK_VERSION}

# Provider jars are built inside the image build, so no host Maven is needed.
# Jars are platform independent: build once on the runner's native platform.
FROM --platform=$BUILDPLATFORM maven:3.9-eclipse-temurin-21 AS spis
ARG KEYCLOAK_VERSION
WORKDIR /src
COPY custom-group-attr-mapper custom-group-attr-mapper
COPY custom-phone-otp-authenticator custom-phone-otp-authenticator
COPY custom-account-expiry-spi custom-account-expiry-spi
COPY custom-async-email-spi custom-async-email-spi
COPY custom-delegated-admin-guard-spi custom-delegated-admin-guard-spi
COPY custom-password-phrase-policy-spi custom-password-phrase-policy-spi
COPY custom-failure-logs-event-listener-spi custom-failure-logs-event-listener-spi
COPY custom-user-onboarding-email-spi custom-user-onboarding-email-spi
RUN --mount=type=cache,target=/root/.m2 set -eu; \
    for pom in custom-*/pom.xml; do \
      mvn -q -B -f "$pom" -Dkeycloak.version="${KEYCLOAK_VERSION}" -DskipTests package; \
    done; \
    mkdir /jars; cp custom-*/target/*.jar /jars/

FROM fedora:35 AS build-tools
RUN dnf install -y jq curl findutils \
    && mkdir -p /export-libs \
    && cp /usr/bin/jq /export-libs/ \
    && cp /usr/bin/curl /export-libs/ \
    && ldd /usr/bin/jq /usr/bin/curl | grep "=> /" | awk '{print $3}' | sort -u | xargs -I '{}' cp -v '{}' /export-libs/

FROM ${KEYCLOAK_IMAGE}
USER root
WORKDIR /opt/keycloak

ARG KC_DB=postgres
ARG KC_FEATURES=admin-fine-grained-authz:v2,passkeys:v1,recovery-codes:v1,impersonation:v1
ARG KC_HTTP_RELATIVE_PATH=/
ARG KC_HTTP_MANAGEMENT_RELATIVE_PATH=/management
ARG KC_HTTP_MANAGEMENT_HEALTH_ENABLED=true
ARG KC_METRICS_ENABLED=true
ARG THEME_ASSET_VERSION=dev1

COPY --from=build-tools /export-libs/* /usr/lib64/
RUN cp /usr/lib64/jq /usr/local/bin/jq && cp /usr/lib64/curl /usr/local/bin/curl && chmod +x /usr/local/bin/jq /usr/local/bin/curl

COPY --from=spis /jars/ /opt/keycloak/providers/

# Theme changes are frequent; keep this last before kc build for better cache reuse.
COPY theme /opt/keycloak/themes
COPY older_sso/groups_tree.json /opt/keycloak/import/groups_tree.json
COPY older_sso/groups_expected.tsv /opt/keycloak/import/groups_expected.tsv
COPY admin-console/src/config/designations.json /opt/keycloak/import/designations.json
COPY scripts/kc_auth.sh /opt/keycloak/scripts/kc_auth.sh
COPY scripts/ensure_automation_client.sh /opt/keycloak/scripts/ensure_automation_client.sh
COPY scripts/step1_bootstrap_docker.sh /opt/keycloak/scripts/step1_bootstrap_docker.sh
COPY scripts/step2_realm_config_docker.sh /opt/keycloak/scripts/step2_realm_config_docker.sh
COPY scripts/step3_claims_config_docker.sh /opt/keycloak/scripts/step3_claims_config_docker.sh
COPY scripts/step4_otp_config_docker.sh /opt/keycloak/scripts/step4_otp_config_docker.sh
COPY scripts/step5_expiry_config_docker.sh /opt/keycloak/scripts/step5_expiry_config_docker.sh
COPY scripts/step6_client_admin_setup.sh /opt/keycloak/scripts/step6_client_admin_setup.sh
COPY scripts/step7_approles_bootstrap.sh /opt/keycloak/scripts/step7_approles_bootstrap.sh
COPY scripts/step8_auditor_setup.sh /opt/keycloak/scripts/step8_auditor_setup.sh
COPY scripts/step9_audit_archival_setup.sh /opt/keycloak/scripts/step9_audit_archival_setup.sh
COPY scripts/step10_user_onboarding_setup.sh /opt/keycloak/scripts/step10_user_onboarding_setup.sh

RUN find /opt/keycloak/themes -type d -exec chmod 755 {} + \
    && find /opt/keycloak/themes -type f -exec chmod 644 {} + \
    && chmod 644 /opt/keycloak/import/groups_tree.json /opt/keycloak/import/groups_expected.tsv /opt/keycloak/import/designations.json \
    && chmod 755 /opt/keycloak/scripts/step*.sh

RUN set -eu; \
    version="${THEME_ASSET_VERSION}"; \
    for theme_dir in /opt/keycloak/themes/admin-vg-custom/admin /opt/keycloak/themes/vg/admin /opt/keycloak/themes/vg-master/admin; do \
      props="${theme_dir}/theme.properties"; \
      [ -f "${props}" ] || continue; \
      for asset in async-email-menu.v2.js phone-otp-menu.v2.js account-expiry-menu.v2.js; do \
        src="${theme_dir}/resources/js/${asset}"; \
        [ -f "${src}" ] || continue; \
        dst="${theme_dir}/resources/js/${asset%.js}-${version}.js"; \
        cp "${src}" "${dst}"; \
        sed -i "s|${asset}|${asset%.js}-${version}.js|g" "${props}"; \
      done; \
    done

USER keycloak
ENV KC_DB=${KC_DB}
ENV KC_FEATURES=${KC_FEATURES}
ENV KC_HTTP_RELATIVE_PATH=${KC_HTTP_RELATIVE_PATH}
ENV KC_HTTP_MANAGEMENT_RELATIVE_PATH=${KC_HTTP_MANAGEMENT_RELATIVE_PATH}
ENV KC_HTTP_MANAGEMENT_HEALTH_ENABLED=${KC_HTTP_MANAGEMENT_HEALTH_ENABLED}
ENV KC_METRICS_ENABLED=${KC_METRICS_ENABLED}
ENV THEME_ASSET_VERSION=${THEME_ASSET_VERSION}
RUN /opt/keycloak/bin/kc.sh build --health-enabled=true

ENTRYPOINT ["/opt/keycloak/bin/kc.sh"]
