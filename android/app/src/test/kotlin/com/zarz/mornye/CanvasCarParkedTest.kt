package com.zarz.mornye

import androidx.car.app.hardware.common.CarValue
import androidx.car.app.hardware.info.Speed
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CanvasCarParkedTest {
    @Test
    fun onlyAKnownZeroSpeedIsParked() {
        assertTrue(isCarParked(CarValue.STATUS_SUCCESS, 0f))
        assertFalse(isCarParked(CarValue.STATUS_SUCCESS, 3f))
        assertFalse(isCarParked(CarValue.STATUS_SUCCESS, -3f))
        assertFalse(isCarParked(CarValue.STATUS_SUCCESS, null))
        assertFalse(isCarParked(CarValue.STATUS_UNKNOWN, 0f))
        assertFalse(isCarParked(CarValue.STATUS_UNAVAILABLE, 0f))
        assertFalse(isCarParked(CarValue.STATUS_UNIMPLEMENTED, 0f))
    }

    @Test
    fun displaySpeedStandsInForMissingRawSpeed() {
        val missing = CarValue<Float>(null, 0, CarValue.STATUS_UNAVAILABLE)
        val display = CarValue(10f, 0, CarValue.STATUS_SUCCESS)
        val raw = CarValue(0f, 0, CarValue.STATUS_SUCCESS)
        val onlyDisplay = Speed.Builder()
            .setRawSpeedMetersPerSecond(missing)
            .setDisplaySpeedMetersPerSecond(display)
            .build()
        val both = Speed.Builder()
            .setRawSpeedMetersPerSecond(raw)
            .setDisplaySpeedMetersPerSecond(display)
            .build()
        assertEquals(10f, knownSpeed(onlyDisplay).value)
        assertEquals(0f, knownSpeed(both).value)
    }
}
