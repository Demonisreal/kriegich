package de.schritt.schritt

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.os.Build
import android.os.PersistableBundle
import androidx.credentials.CreateCredentialResponse
import androidx.credentials.CreatePasswordRequest
import androidx.credentials.CreatePublicKeyCredentialRequest
import androidx.credentials.CreatePublicKeyCredentialResponse
import androidx.credentials.Credential
import androidx.credentials.CredentialManager
import androidx.credentials.CredentialManagerCallback
import androidx.credentials.GetCredentialRequest
import androidx.credentials.GetCredentialResponse
import androidx.credentials.GetPublicKeyCredentialOption
import androidx.credentials.PublicKeyCredential
import androidx.credentials.exceptions.CreateCredentialCancellationException
import androidx.credentials.exceptions.CreateCredentialException
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.domerrors.InvalidStateError
import androidx.credentials.exceptions.publickeycredential.CreatePublicKeyCredentialDomException
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONException

object Passwords {
    fun attach(activity: Activity, messenger: BinaryMessenger) {
        MethodChannel(messenger, "schritt/passwords").setMethodCallHandler { call, result ->
            when (call.method) {
                "save" -> save(activity, call.argument<String>("name")!!, call.argument<String>("password")!!, result)
                // darunter fände die Bibliothek ohne Googles Zusatz keinen Passwortmanager
                "passkeys" -> result.success(Build.VERSION.SDK_INT >= 34)
                "passkeyNew" -> passkeyNew(activity, call.arguments as String, result)
                "passkeyGet" -> passkeyGet(activity, call.arguments as String, result)
                "copy" -> {
                    copy(activity, call.arguments as String)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun save(activity: Activity, name: String, password: String, result: MethodChannel.Result) {
        CredentialManager.create(activity).createCredentialAsync(
            activity,
            CreatePasswordRequest(id = name, password = password),
            null,
            activity.mainExecutor,
            object : CredentialManagerCallback<CreateCredentialResponse, CreateCredentialException> {
                override fun onResult(response: CreateCredentialResponse) = result.success(true)

                override fun onError(e: CreateCredentialException) {
                    if (e is CreateCredentialCancellationException) result.success(false) else result.error(e.type, null, null)
                }
            },
        )
    }

    private fun passkeyNew(activity: Activity, options: String, result: MethodChannel.Result) {
        val request = try {
            CreatePublicKeyCredentialRequest(options)
        } catch (e: JSONException) {
            return result.error("bad_options", null, null)
        } catch (e: IllegalArgumentException) {
            return result.error("bad_options", null, null)
        }
        CredentialManager.create(activity).createCredentialAsync(
            activity,
            request,
            null,
            activity.mainExecutor,
            object : CredentialManagerCallback<CreateCredentialResponse, CreateCredentialException> {
                override fun onResult(response: CreateCredentialResponse) = answer(result, passkeyMade(response))

                override fun onError(e: CreateCredentialException) {
                    if (e is CreateCredentialCancellationException) result.success(null) else result.error(passkeyFault(e), null, null)
                }
            },
        )
    }

    private fun passkeyGet(activity: Activity, options: String, result: MethodChannel.Result) {
        val option = try {
            GetPublicKeyCredentialOption(options)
        } catch (e: IllegalArgumentException) {
            return result.error("bad_options", null, null)
        }
        CredentialManager.create(activity).getCredentialAsync(
            activity,
            GetCredentialRequest(listOf(option)),
            null,
            activity.mainExecutor,
            object : CredentialManagerCallback<GetCredentialResponse, GetCredentialException> {
                override fun onResult(response: GetCredentialResponse) = answer(result, passkeySigned(response.credential))

                override fun onError(e: GetCredentialException) {
                    if (e is GetCredentialCancellationException) result.success(null) else result.error(e.type, null, null)
                }
            },
        )
    }

    private fun answer(result: MethodChannel.Result, json: String?) =
        if (json == null) result.error("bad_answer", null, null) else result.success(json)

    private fun copy(activity: Activity, password: String) {
        val clip = ClipData.newPlainText("Passwort", password)
        // als Text geschrieben, die Konstante gibt es erst ab Android 13
        clip.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
        activity.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
    }
}

// kann die Bibliothek die Antwort nicht lesen, kommt eine andere Klasse an
internal fun passkeyMade(response: CreateCredentialResponse) =
    (response as? CreatePublicKeyCredentialResponse)?.registrationResponseJson

internal fun passkeySigned(credential: Credential) = (credential as? PublicKeyCredential)?.authenticationResponseJson

// nur die Art, die Meldung des Passwortmanagers bleibt hier
internal fun passkeyFault(e: CreateCredentialException) =
    if (e is CreatePublicKeyCredentialDomException && e.domError is InvalidStateError) "passkey_there" else e.type
