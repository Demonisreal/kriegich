package de.schritt.schritt

import android.os.Bundle
import androidx.credentials.CreateCustomCredentialResponse
import androidx.credentials.CustomCredential
import androidx.credentials.exceptions.CreateCredentialNoCreateOptionException
import androidx.credentials.exceptions.domerrors.InvalidStateError
import androidx.credentials.exceptions.domerrors.NotAllowedError
import androidx.credentials.exceptions.publickeycredential.CreatePublicKeyCredentialDomException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

class PasswordsTest {
    // so kommt an, was die Bibliothek nicht lesen kann
    @Test
    fun kaputteAntwort() {
        assertNull(passkeyMade(CreateCustomCredentialResponse("kaputt", Bundle())))
        assertNull(passkeySigned(CustomCredential("kaputt", Bundle())))
    }

    @Test
    fun schonEinPasskeyDa() {
        assertEquals("passkey_there", passkeyFault(CreatePublicKeyCredentialDomException(InvalidStateError(), "geheim")))
    }

    @Test
    fun sonstNurDieArt() {
        val refused = passkeyFault(CreatePublicKeyCredentialDomException(NotAllowedError(), "geheim"))
        assertEquals(
            "androidx.credentials.TYPE_CREATE_PUBLIC_KEY_CREDENTIAL_DOM_EXCEPTION/androidx.credentials.TYPE_NOT_ALLOWED_ERROR",
            refused,
        )
        assertFalse(refused.contains("geheim"))
        assertEquals(
            "android.credentials.CreateCredentialException.TYPE_NO_CREATE_OPTIONS",
            passkeyFault(CreateCredentialNoCreateOptionException("geheim")),
        )
    }
}
