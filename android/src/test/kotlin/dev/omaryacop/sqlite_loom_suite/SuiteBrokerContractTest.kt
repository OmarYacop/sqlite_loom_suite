package dev.omaryacop.sqlite_loom_suite

import android.content.pm.PackageManager
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class SuiteBrokerContractTest {
    @Test
    fun suiteIdsRejectPathSyntaxAndOversizedInput() {
        assertTrue(SuiteBrokerContract.isValidSuiteId("example.publisher.shared"))
        assertFalse(SuiteBrokerContract.isValidSuiteId("../shared"))
        assertFalse(SuiteBrokerContract.isValidSuiteId("a".repeat(201)))
    }

    @Test
    fun callerPolicyAllowsSameUidOrSameSignerOnly() {
        assertTrue(
            SuiteBrokerContract.isAuthorized(
                callingUid = 1000,
                hostUid = 1000,
                signatureResult = PackageManager.SIGNATURE_NO_MATCH,
            ),
        )
        assertTrue(
            SuiteBrokerContract.isAuthorized(
                callingUid = 1001,
                hostUid = 1000,
                signatureResult = PackageManager.SIGNATURE_MATCH,
            ),
        )
        assertFalse(
            SuiteBrokerContract.isAuthorized(
                callingUid = 1001,
                hostUid = 1000,
                signatureResult = PackageManager.SIGNATURE_NO_MATCH,
            ),
        )
    }
}
