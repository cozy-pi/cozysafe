package com.cozypi.cozysafe

import android.app.Activity
import android.app.PendingIntent
import android.content.Intent
import android.util.Base64
import androidx.annotation.RequiresApi
import androidx.credentials.CreatePublicKeyCredentialRequest
import androidx.credentials.CreatePublicKeyCredentialResponse
import androidx.credentials.provider.BeginGetCredentialResponse
import androidx.credentials.provider.BeginGetPublicKeyCredentialOption
import androidx.credentials.provider.CallingAppInfo
import androidx.credentials.provider.PendingIntentHandler
import androidx.credentials.provider.PublicKeyCredentialEntry
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest

/// WebAuthn's JSON around what Rust makes and signs (lib/passkey_flow.dart,
/// app/rust/src/api/passkey.rs), for AutofillActivity in its passkey modes.
///
/// The client data: a browser that may set the origin sends its hash and adds the JSON
/// itself; for any other app it is made here with the app's own origin
/// (`android:apk-key-hash:` and its signing certificate), so a look-alike app's sign-in
/// is refused by the real site.
@RequiresApi(34)
object Passkeys {
    /// What lib/passkey_flow.dart needs: the site, and for making the account and its user
    /// handle, for signing in the client data hash and the ids the site accepts.
    fun request(a: Activity): Map<String, Any?> = try {
        if (a.intent.getStringExtra(AutofillActivity.MODE) == AutofillActivity.MODE_PASSKEY_CREATE) create(a) else get(a)
    } catch (_: Exception) {
        mapOf("mode" to "cancel")
    }

    private var clientData: String? = null
    private var option: BeginGetPublicKeyCredentialOption? = null

    private fun create(a: Activity): Map<String, Any?> {
        val req = PendingIntentHandler.retrieveProviderCreateCredentialRequest(a.intent) ?: return mapOf("mode" to "cancel")
        val call = req.callingRequest as? CreatePublicKeyCredentialRequest ?: return mapOf("mode" to "cancel")
        val j = JSONObject(call.requestJson)
        val rp = j.getJSONObject("rp").optString("id")
        val user = j.getJSONObject("user")
        val algs = j.optJSONArray("pubKeyCredParams") ?: JSONArray()
        val es256 = (0 until algs.length()).any { algs.getJSONObject(it).optInt("alg") == -7 }
        if (rp.isEmpty() || !es256) return mapOf("mode" to "cancel")
        clientData = if (call.clientDataHash != null) null else clientJson("webauthn.create", j.getString("challenge"), req.callingAppInfo)
        return mapOf(
            "mode" to AutofillActivity.MODE_PASSKEY_CREATE,
            "host" to rp,
            "account" to user.optString("name").ifEmpty { user.optString("displayName") },
            "handle" to user.getString("id"),
        )
    }

    private fun get(a: Activity): Map<String, Any?> {
        val req = PendingIntentHandler.retrieveBeginGetCredentialRequest(a.intent) ?: return mapOf("mode" to "cancel")
        val opt = req.beginGetCredentialOptions.filterIsInstance<BeginGetPublicKeyCredentialOption>().firstOrNull()
            ?: return mapOf("mode" to "cancel")
        val j = JSONObject(opt.requestJson)
        val rp = j.optString("rpId")
        val app = req.callingAppInfo
        if (rp.isEmpty() || app == null) return mapOf("mode" to "cancel")
        option = opt
        clientData = null
        val hash = opt.clientDataHash ?: run {
            val json = clientJson("webauthn.get", j.getString("challenge"), app)
            clientData = json
            MessageDigest.getInstance("SHA-256").digest(json.toByteArray())
        }
        val allowed = j.optJSONArray("allowCredentials") ?: JSONArray()
        return mapOf(
            "mode" to AutofillActivity.MODE_PASSKEY_GET,
            "host" to rp,
            "hash" to hash,
            "allowed" to (0 until allowed.length()).map { allowed.getJSONObject(it).optString("id") },
        )
    }

    /// Made: the public part back to the app or site that asked.
    fun made(a: Activity, m: Map<*, *>?) {
        if (m == null) return cancel(a)
        val id = m["credentialId"] as? String ?: return cancel(a)
        val response = JSONObject()
            .put("clientDataJSON", b64(clientData ?: "{}"))
            .put("attestationObject", m["attestationObject"])
            .put("authenticatorData", m["authenticatorData"])
            .put("publicKey", m["publicKey"])
            .put("publicKeyAlgorithm", -7)
            .put("transports", JSONArray(listOf("internal", "hybrid")))
        val json = JSONObject()
            .put("id", id)
            .put("rawId", id)
            .put("type", "public-key")
            .put("authenticatorAttachment", "platform")
            .put("response", response)
            .put("clientExtensionResults", JSONObject().put("credProps", JSONObject().put("rk", true)))
        val result = Intent()
        PendingIntentHandler.setCreateCredentialResponse(result, CreatePublicKeyCredentialResponse(json.toString()))
        a.setResult(Activity.RESULT_OK, result)
        a.finish()
    }

    /// Signed: one line per passkey in Android's sheet, each carrying its finished sign-in.
    fun signed(a: Activity, list: List<*>?) {
        val opt = option ?: return cancel(a)
        val entries = (list ?: emptyList<Any>()).mapIndexedNotNull { i, raw ->
            val m = raw as? Map<*, *> ?: return@mapIndexedNotNull null
            val id = m["credentialId"] as? String ?: return@mapIndexedNotNull null
            val response = JSONObject()
                .put("clientDataJSON", b64(clientData ?: "{}"))
                .put("authenticatorData", m["authenticatorData"])
                .put("signature", m["signature"])
                .put("userHandle", m["userHandle"])
            val json = JSONObject()
                .put("id", id)
                .put("rawId", id)
                .put("type", "public-key")
                .put("authenticatorAttachment", "platform")
                .put("response", response)
                .put("clientExtensionResults", JSONObject())
            val done = PendingIntent.getActivity(
                a,
                100 + i,
                Intent(a, PasskeyDoneActivity::class.java).putExtra(PasskeyDoneActivity.RESPONSE, json.toString()),
                PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val user = (m["user"] as? String).orEmpty().ifEmpty { m["name"] as? String ?: "" }
            PublicKeyCredentialEntry.Builder(a, user, done, opt).setDisplayName(m["name"] as? String).build()
        }
        val result = Intent()
        PendingIntentHandler.setBeginGetCredentialResponse(result, BeginGetCredentialResponse(credentialEntries = entries))
        a.setResult(Activity.RESULT_OK, result)
        a.finish()
    }

    private fun cancel(a: Activity) {
        a.setResult(Activity.RESULT_CANCELED)
        a.finish()
    }

    private fun clientJson(type: String, challenge: String, app: CallingAppInfo): String = JSONObject()
        .put("type", type)
        .put("challenge", challenge)
        .put("origin", appOrigin(app))
        .put("androidPackageName", app.packageName)
        .toString()

    private fun appOrigin(app: CallingAppInfo): String {
        val cert = app.signingInfo.apkContentsSigners.firstOrNull()?.toByteArray() ?: ByteArray(0)
        val hash = MessageDigest.getInstance("SHA-256").digest(cert)
        return "android:apk-key-hash:" + Base64.encodeToString(hash, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
    }

    private fun b64(s: String) = Base64.encodeToString(s.toByteArray(), Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
}
