package com.wanderly.api

import com.wanderly.api.config.WanderlyProperties
import com.wanderly.api.exception.ApiException
import com.wanderly.api.security.AuthRateLimiter
import org.assertj.core.api.Assertions.assertThat
import org.assertj.core.api.Assertions.assertThatCode
import org.assertj.core.api.Assertions.catchThrowableOfType
import org.junit.jupiter.api.Test
import org.springframework.http.HttpStatus
import java.time.Clock
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset

class AuthRateLimiterTest {

    /** A clock the test moves by hand. */
    private class TestClock(var now: Instant = Instant.parse("2026-12-01T10:00:00Z")) : Clock() {
        override fun instant() = now
        override fun getZone(): ZoneId = ZoneOffset.UTC
        override fun withZone(zone: ZoneId?) = this
        fun advance(d: Duration) { now = now.plus(d) }
    }

    private val clock = TestClock()

    private fun limiter(maxFailed: Int = 5, window: Duration = Duration.ofMinutes(15), perIp: Int = 30): AuthRateLimiter {
        val props = WanderlyProperties(
            jwt = WanderlyProperties.Jwt("x", 72),
            cors = WanderlyProperties.Cors(listOf("*")),
            uploads = WanderlyProperties.Uploads("uploads"),
            seed = WanderlyProperties.Seed(false),
            payments = WanderlyProperties.Payments("https://api.example.com", WanderlyProperties.SslCommerz("testbox", "x", true)),
            push = WanderlyProperties.Push(),
            authLimits = WanderlyProperties.AuthLimits(maxFailed, window, perIp),
        )
        return AuthRateLimiter(props, clock)
    }

    private fun tooMany(block: () -> Unit): ApiException {
        val e = catchThrowableOfType(ApiException::class.java) { block() }
        assertThat(e).describedAs("expected 429").isNotNull()
        assertThat(e.status).isEqualTo(HttpStatus.TOO_MANY_REQUESTS)
        return e
    }

    @Test
    fun `an account is locked after five wrong passwords and unlocks when they expire`() {
        val limiter = limiter()
        repeat(4) {
            limiter.checkAccount("rafi@example.com")
            limiter.recordFailedLogin("rafi@example.com")
            clock.advance(Duration.ofMinutes(1))
        }
        limiter.recordFailedLogin("rafi@example.com") // 5th failure at 10:04

        val locked = tooMany { limiter.checkAccount("rafi@example.com") }
        assertThat(locked.retryAfter).isEqualTo(Duration.ofMinutes(11)) // first failure (10:00) expires at 10:15
        assertThat(locked.message).contains("11 minutes")

        clock.advance(Duration.ofMinutes(11))
        assertThatCode { limiter.checkAccount("rafi@example.com") }.doesNotThrowAnyException()
    }

    @Test
    fun `emails are matched case-insensitively and other accounts are unaffected`() {
        val limiter = limiter(maxFailed = 2)
        limiter.recordFailedLogin("Rafi@Example.com")
        limiter.recordFailedLogin(" rafi@example.com ")
        tooMany { limiter.checkAccount("RAFI@example.com") }
        assertThatCode { limiter.checkAccount("nadia@example.com") }.doesNotThrowAnyException()
    }

    @Test
    fun `a successful sign-in clears earlier failures`() {
        val limiter = limiter(maxFailed = 3)
        repeat(2) { limiter.recordFailedLogin("rafi@example.com") }
        limiter.recordSuccessfulLogin("rafi@example.com")
        repeat(2) { limiter.recordFailedLogin("rafi@example.com") }
        assertThatCode { limiter.checkAccount("rafi@example.com") }.doesNotThrowAnyException()
    }

    @Test
    fun `a network gets a per-minute budget of auth requests`() {
        val limiter = limiter(perIp = 3)
        repeat(3) { limiter.checkIp("203.0.113.7") }
        val blocked = tooMany { limiter.checkIp("203.0.113.7") }
        assertThat(blocked.retryAfter).isEqualTo(Duration.ofMinutes(1))
        assertThat(blocked.message).contains("1 minute.")

        assertThatCode { limiter.checkIp("198.51.100.1") }.doesNotThrowAnyException()
        clock.advance(Duration.ofSeconds(61))
        assertThatCode { limiter.checkIp("203.0.113.7") }.doesNotThrowAnyException()
    }

    @Test
    fun `rejected requests do not extend the lockout`() {
        val limiter = limiter(perIp = 2)
        repeat(2) { limiter.checkIp("203.0.113.7") }
        repeat(10) { runCatching { limiter.checkIp("203.0.113.7") } } // hammering while blocked
        clock.advance(Duration.ofSeconds(61))
        assertThatCode { limiter.checkIp("203.0.113.7") }.doesNotThrowAnyException()
    }
}
