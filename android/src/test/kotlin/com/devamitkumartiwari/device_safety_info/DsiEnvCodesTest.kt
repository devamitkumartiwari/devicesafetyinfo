package com.devamitkumartiwari.device_safety_info

import com.devamitkumartiwari.device_safety_info.features.env.DsiEnv
import com.devamitkumartiwari.device_safety_info.features.env.DsiEnvCodes
import com.devamitkumartiwari.device_safety_info.features.env.DsiEnvException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class DsiEnvCodesTest {
    @Test
    fun lengthsAndZeroAreNotErrors() {
        DsiEnvCodes.check(0, 0)
        DsiEnvCodes.check(42, 0)
    }

    @Test
    fun errorsCarryTheirCodeAndExplain() {
        val e = assertFailsWith<DsiEnvException> { DsiEnvCodes.check(DsiEnvCodes.GUARD_REFUSED, 4) }
        assertEquals(DsiEnvCodes.GUARD_REFUSED, e.code)
        assertTrue(e.message!!.contains("0x4"))
        val missing = assertFailsWith<DsiEnvException> { DsiEnvCodes.check(DsiEnvCodes.NOT_FOUND, 0, "API_KEY") }
        assertEquals("No secure env key API_KEY.", missing.message)
        val locked = assertFailsWith<DsiEnvException> { DsiEnvCodes.check(DsiEnvCodes.LOCKED, 0, "PIN") }
        assertTrue(locked.message!!.startsWith("PIN needs biometric"))
    }

    @Test
    fun unconfiguredAndRemoteBuildsAreExplained() {
        assertEquals(
            DsiEnvCodes.NOT_CONFIGURED,
            assertFailsWith<DsiEnvException> { DsiEnvCodes.checkOpenable(0) }.code,
        )
        assertEquals(
            DsiEnvCodes.REMOTE_REQUIRED,
            assertFailsWith<DsiEnvException> {
                DsiEnvCodes.checkOpenable(DsiEnvCodes.INFO_CONFIGURED or DsiEnvCodes.INFO_REMOTE)
            }.code,
        )
        // Opened from Dart already: fine.
        DsiEnvCodes.checkOpenable(DsiEnvCodes.INFO_CONFIGURED or DsiEnvCodes.INFO_REMOTE or DsiEnvCodes.INFO_OPEN)
    }

    @Test
    fun guardMasksMatchTheDartSide() {
        // EnvGuard.standard / strict in lib/src/features/env/domain/env_guard.dart.
        assertEquals(487, DsiEnv.GUARD_STANDARD)
        assertEquals(487 or 8 or 512 or 1024, DsiEnv.GUARD_STRICT)
    }
}
