package com.wanderly.api

import com.wanderly.api.service.TripAssistantService
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.Test

class TripAssistantServiceTest {

    @Test
    fun `parses days, nights and weekends`() {
        assertThat(TripAssistantService.parseDays("plan a 4-day trip")).isEqualTo(4)
        assertThat(TripAssistantService.parseDays("3 nights in bali")).isEqualTo(4)
        assertThat(TripAssistantService.parseDays("a weekend away")).isEqualTo(2)
        assertThat(TripAssistantService.parseDays("somewhere nice")).isNull()
    }

    @Test
    fun `parses budgets in taka, thousands and lakh`() {
        assertThat(TripAssistantService.parseBudget("under ৳20,000")).isEqualTo(20000)
        assertThat(TripAssistantService.parseBudget("budget 25k")).isEqualTo(25000)
        assertThat(TripAssistantService.parseBudget("budget 2 lakh")).isEqualTo(200000)
        assertThat(TripAssistantService.parseBudget("15000 tk")).isEqualTo(15000)
        assertThat(TripAssistantService.parseBudget("4 day trip")).isNull()
    }

    @Test
    fun `parses travellers`() {
        assertThat(TripAssistantService.parseTravelers("weekend in sajek for 4 friends")).isEqualTo(4)
        assertThat(TripAssistantService.parseTravelers("honeymoon in maldives")).isEqualTo(2)
        assertThat(TripAssistantService.parseTravelers("solo trip")).isNull()
    }
}
