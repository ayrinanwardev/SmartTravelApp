package com.wanderly.api.security

import com.wanderly.api.config.WanderlyProperties
import com.wanderly.api.exception.ApiException
import org.springframework.stereotype.Component
import java.time.Clock
import java.time.Duration
import java.time.Instant
import java.util.ArrayDeque
import java.util.concurrent.ConcurrentHashMap

/**
 * Brute-force protection for sign-in and sign-up.
 *
 * - **Per account:** after [WanderlyProperties.AuthLimits.maxFailedLogins] wrong passwords within
 *   [WanderlyProperties.AuthLimits.failureWindow], that email is locked until the oldest failure
 *   expires. It applies whether or not the account exists, so the response never reveals
 *   which emails are registered.
 * - **Per client IP:** at most [WanderlyProperties.AuthLimits.requestsPerIpPerMinute] sign-in and
 *   sign-up requests per minute, which slows down credential stuffing across many accounts.
 *
 * Sliding windows of timestamps, kept in memory: correct for a single instance (as on Render).
 * Running several instances would need a shared store such as Redis.
 */
@Component
class AuthRateLimiter(props: WanderlyProperties, private val clock: Clock) {

    private val limits = props.authLimits
    private val failedLogins = ConcurrentHashMap<String, ArrayDeque<Instant>>()
    private val ipRequests = ConcurrentHashMap<String, ArrayDeque<Instant>>()

    companion object {
        private val IP_WINDOW: Duration = Duration.ofMinutes(1)

        /** Above this many tracked keys, expired ones are swept so memory stays bounded. */
        private const val SWEEP_THRESHOLD = 10_000
    }

    /** Counts this request against [ip]; throws 429 when the per-minute budget is used up. */
    fun checkIp(ip: String) {
        val now = clock.instant()
        val retryAfter = record(ipRequests, ip, now, IP_WINDOW, limits.requestsPerIpPerMinute)
        if (retryAfter != null) {
            throw ApiException.tooManyRequests("Too many requests from your network. Try again in ${humanize(retryAfter)}.", retryAfter)
        }
    }

    /** Throws 429 if [email] is locked after too many wrong passwords. */
    fun checkAccount(email: String) {
        val now = clock.instant()
        val window = limits.failureWindow
        val retryAfter = failedLogins[key(email)]?.let { synchronized(it) { prune(it, now, window); retryAfter(it, now, window, limits.maxFailedLogins) } }
        if (retryAfter != null) {
            throw ApiException.tooManyRequests("Too many failed sign-in attempts. Try again in ${humanize(retryAfter)}.", retryAfter)
        }
    }

    fun recordFailedLogin(email: String) {
        record(failedLogins, key(email), clock.instant(), limits.failureWindow, Int.MAX_VALUE)
    }

    fun recordSuccessfulLogin(email: String) {
        failedLogins.remove(key(email))
    }

    private fun key(email: String) = email.trim().lowercase()

    /** Adds [now] to [key]'s window unless it is already full; returns the wait if it is full. */
    private fun record(map: ConcurrentHashMap<String, ArrayDeque<Instant>>, key: String, now: Instant, window: Duration, max: Int): Duration? {
        if (map.size > SWEEP_THRESHOLD) sweep(map, now, window)
        val times = map.computeIfAbsent(key) { ArrayDeque() }
        synchronized(times) {
            prune(times, now, window)
            retryAfter(times, now, window, max)?.let { return it }
            times.addLast(now)
            return null
        }
    }

    private fun prune(times: ArrayDeque<Instant>, now: Instant, window: Duration) {
        val cutoff = now.minus(window)
        while (times.isNotEmpty() && !times.peekFirst().isAfter(cutoff)) times.pollFirst()
    }

    private fun retryAfter(times: ArrayDeque<Instant>, now: Instant, window: Duration, max: Int): Duration? =
        if (times.size < max) null else Duration.between(now, times.peekFirst().plus(window)).coerceAtLeast(Duration.ofSeconds(1))

    private fun sweep(map: ConcurrentHashMap<String, ArrayDeque<Instant>>, now: Instant, window: Duration) {
        val cutoff = now.minus(window)
        map.entries.removeIf { (_, times) -> synchronized(times) { times.isEmpty() || !times.peekLast().isAfter(cutoff) } }
    }

    private fun humanize(d: Duration): String {
        val seconds = d.seconds.coerceAtLeast(1)
        if (seconds < 60) return plural(seconds, "second")
        return plural((seconds + 59) / 60, "minute")
    }

    private fun plural(n: Long, unit: String) = if (n == 1L) "1 $unit" else "$n ${unit}s"
}
