package com.wanderly.api

import com.wanderly.api.config.ProductionConfigGuard
import com.wanderly.api.config.WanderlyProperties
import org.assertj.core.api.Assertions.assertThat
import org.assertj.core.api.Assertions.assertThatThrownBy
import org.junit.jupiter.api.Test

class ProductionConfigGuardTest {

    private fun props(
        jwtSecret: String = "c3Ryb25nLXByb2R1Y3Rpb24tc2VjcmV0LWtleS1mb3ItdGVzdHMtMTIzNDU2",
        publicBaseUrl: String = "https://wanderly-api.example.com",
        sandbox: Boolean = true,
        storeId: String = "testbox",
    ) = WanderlyProperties(
        jwt = WanderlyProperties.Jwt(jwtSecret, 72),
        cors = WanderlyProperties.Cors(listOf("*")),
        uploads = WanderlyProperties.Uploads("uploads"),
        seed = WanderlyProperties.Seed(false),
        payments = WanderlyProperties.Payments(publicBaseUrl, WanderlyProperties.SslCommerz(storeId, "secret", sandbox)),
        push = WanderlyProperties.Push(),
    )

    @Test
    fun `a correctly configured production instance passes`() {
        assertThat(ProductionConfigGuard.problems(props())).isEmpty()
        ProductionConfigGuard(props()).afterPropertiesSet() // does not throw
    }

    @Test
    fun `the public development JWT key is rejected`() {
        assertThat(ProductionConfigGuard.problems(props(jwtSecret = ProductionConfigGuard.DEV_JWT_SECRET)))
            .singleElement().asString().contains("JWT_SECRET")
    }

    @Test
    fun `payment callback URL must be public https without a trailing slash`() {
        listOf("http://localhost:8080", "https://127.0.0.1", "http://10.0.2.2:8080").forEach {
            assertThat(ProductionConfigGuard.problems(props(publicBaseUrl = it)))
                .describedAs(it).singleElement().asString().contains("never be confirmed")
        }
        assertThat(ProductionConfigGuard.problems(props(publicBaseUrl = "http://api.example.com")))
            .singleElement().asString().contains("https")
        assertThat(ProductionConfigGuard.problems(props(publicBaseUrl = "https://api.example.com/")))
            .singleElement().asString().contains("must not end with '/'")
        assertThat(ProductionConfigGuard.problems(props(publicBaseUrl = "not a url")))
            .singleElement().asString().contains("not a valid URL")
    }

    @Test
    fun `live payments need a live store`() {
        assertThat(ProductionConfigGuard.problems(props(sandbox = false, storeId = "testbox")))
            .singleElement().asString().contains("SSLCOMMERZ_STORE_ID")
        assertThat(ProductionConfigGuard.problems(props(sandbox = false, storeId = "wanderlylive"))).isEmpty()
    }

    @Test
    fun `startup fails listing every problem at once`() {
        val bad = props(jwtSecret = ProductionConfigGuard.DEV_JWT_SECRET, publicBaseUrl = "http://localhost:8080")
        assertThatThrownBy { ProductionConfigGuard(bad).afterPropertiesSet() }
            .isInstanceOf(IllegalStateException::class.java)
            .hasMessageContaining("2 problems")
            .hasMessageContaining("JWT_SECRET")
            .hasMessageContaining("PUBLIC_BASE_URL")
            .hasMessageContaining("ENFORCE_PRODUCTION_CONFIG=false")
    }
}
