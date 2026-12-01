package com.wanderly.api.config

import org.slf4j.LoggerFactory
import org.springframework.beans.factory.InitializingBean
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty
import org.springframework.stereotype.Component
import java.net.URI

/**
 * Refuses to start a production instance with settings that would break it quietly.
 *
 * Each of these has a working default for local development, which is exactly why a missing
 * environment variable on the server goes unnoticed: the app boots, health is green, and the
 * failure only shows up later (e.g. a paid booking that never gets confirmed because SSLCommerz
 * was told to call back `localhost`). Failing at startup, with every problem listed at once,
 * turns that into a deploy that visibly doesn't go live.
 *
 * Enabled by `wanderly.config.enforce-production=true` (on in the `supabase` profile). For a
 * local run against a production-like database, set `ENFORCE_PRODUCTION_CONFIG=false`.
 */
@Component
@ConditionalOnProperty(name = ["wanderly.config.enforce-production"], havingValue = "true")
class ProductionConfigGuard(private val props: WanderlyProperties) : InitializingBean {

    companion object {
        private val log = LoggerFactory.getLogger(ProductionConfigGuard::class.java)

        /** The development key from application.yml; anyone can read it in the repository. */
        const val DEV_JWT_SECRET = "d2FuZGVybHktZGV2LXNlY3JldC1rZXktY2hhbmdlLW1lLWluLXByb2R1Y3Rpb24tcGxlYXNlIQ=="

        private const val SANDBOX_STORE_ID = "testbox"
        private val LOCAL_HOSTS = setOf("localhost", "127.0.0.1", "0.0.0.0", "10.0.2.2", "::1")

        /** All problems with [props] for a production deployment; empty when it is safe to start. */
        fun problems(props: WanderlyProperties): List<String> = buildList {
            if (props.jwt.secret.trim() == DEV_JWT_SECRET) {
                add("JWT_SECRET is the public development key. Generate a new one (see .env.example); anyone could forge tokens with this one.")
            }

            val base = props.payments.publicBaseUrl.trim()
            val uri = runCatching { URI(base) }.getOrNull()
            when {
                uri?.host == null -> add("PUBLIC_BASE_URL '$base' is not a valid URL. Set it to this server's public address, e.g. https://wanderly-api.onrender.com.")
                uri.host.lowercase() in LOCAL_HOSTS -> add("PUBLIC_BASE_URL is '$base'. SSLCommerz sends payment callbacks there, so payments would never be confirmed. Set it to this server's public https address.")
                uri.scheme != "https" -> add("PUBLIC_BASE_URL '$base' must use https; payment gateways call it with customers' payment results.")
                base.endsWith("/") -> add("PUBLIC_BASE_URL '$base' must not end with '/'; callback URLs are appended to it.")
            }

            val ssl = props.payments.sslcommerz
            if (!ssl.sandbox && ssl.storeId == SANDBOX_STORE_ID) {
                add("SSLCOMMERZ_SANDBOX is false but SSLCOMMERZ_STORE_ID is the sandbox store '$SANDBOX_STORE_ID'. Set your live store credentials, or keep sandbox mode on.")
            }
        }
    }

    override fun afterPropertiesSet() {
        val problems = problems(props)
        check(problems.isEmpty()) {
            buildString {
                append("Unsafe production configuration (").append(problems.size).append(" problem")
                if (problems.size > 1) append('s')
                append("). Fix the environment variables below, or set ENFORCE_PRODUCTION_CONFIG=false for a local run:")
                problems.forEach { append("\n  - ").append(it) }
            }
        }
        log.info("Production configuration checks passed")
    }
}
