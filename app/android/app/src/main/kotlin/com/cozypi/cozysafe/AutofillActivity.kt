package com.cozypi.cozysafe

import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.service.autofill.Dataset
import android.view.WindowManager
import android.view.autofill.AutofillId
import android.view.autofill.AutofillManager
import android.view.autofill.AutofillValue
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// The page another app's login field opens (CozyAutofillService): lib/autofill_main.dart
/// unlocks a vault with the fingerprint, lists its logins for the site and hands back the
/// one picked; after Android's "Save to Cozy Safe?" it unlocks and saves the login that
/// was just sent (MODE_SAVE); from CozyCredentialService it makes a passkey or signs in
/// with one (Passkeys.kt). It runs in its own process (AndroidManifest.xml), so it never touches a
/// vault open in the app itself, and it closes as soon as it answers.
@RequiresApi(26)
class AutofillActivity : FlutterFragmentActivity() {
    override fun getDartEntrypointFunctionName() = "autofillMain"

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "cozysafe/autofill").setMethodCallHandler { call, result ->
            when (call.method) {
                "request" -> result.success(
                    when (intent.getStringExtra(MODE)) {
                        MODE_PASSKEY_CREATE, MODE_PASSKEY_GET ->
                            if (Build.VERSION.SDK_INT >= 34) Passkeys.request(this) else mapOf("mode" to "cancel")
                        else -> mapOf(
                            "host" to (intent.getStringExtra(HOST) ?: ""),
                            "mode" to (intent.getStringExtra(MODE) ?: "fill"),
                            "web" to intent.getBooleanExtra(WEB, false),
                            "account" to (intent.getStringExtra(ACCOUNT) ?: ""),
                            "password" to (intent.getStringExtra(PASSWORD) ?: ""),
                            "name" to intent.getStringExtra(NAME),
                        )
                    },
                )
                "passkeyMade" -> {
                    if (Build.VERSION.SDK_INT >= 34) Passkeys.made(this, call.arguments as? Map<*, *>) else finish()
                    result.success(null)
                }
                "passkeysSigned" -> {
                    if (Build.VERSION.SDK_INT >= 34) Passkeys.signed(this, call.arguments as? List<*>) else finish()
                    result.success(null)
                }
                "saved" -> {
                    setResult(RESULT_OK)
                    finish()
                    result.success(null)
                }
                "fill" -> {
                    fill(call.argument<String>("username") ?: "", call.argument<String>("password") ?: "")
                    result.success(null)
                }
                "cancel" -> {
                    setResult(RESULT_CANCELED)
                    finish()
                    result.success(null)
                }
                // The app's own channel answers these; here there is nothing to set up.
                "enabled" -> result.success(true)
                "openSettings" -> result.success(null)
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun fill(username: String, password: String) {
        val userId = intent.getParcelableExtra<AutofillId>(USER_ID)
        val passwordId = intent.getParcelableExtra<AutofillId>(PASSWORD_ID)
        if (passwordId == null) {
            setResult(RESULT_CANCELED)
            return finish()
        }
        val line = RemoteViews(packageName, R.layout.autofill_line).apply {
            setTextViewText(R.id.autofill_text, username.ifEmpty { applicationInfo.loadLabel(packageManager).toString() })
        }
        val set = Dataset.Builder(line)
        if (userId != null && username.isNotEmpty()) set.setValue(userId, AutofillValue.forText(username))
        set.setValue(passwordId, AutofillValue.forText(password))
        setResult(RESULT_OK, Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, set.build()))
        finish()
    }

    companion object {
        const val HOST = "host"
        const val USER_ID = "userId"
        const val PASSWORD_ID = "passwordId"
        const val MODE = "mode"
        const val MODE_SAVE = "save"
        /// From CozyCredentialService (Android 14+): make a passkey, or sign in with one.
        const val MODE_PASSKEY_CREATE = "passkey-create"
        const val MODE_PASSKEY_GET = "passkey-get"
        const val WEB = "web"
        const val ACCOUNT = "account"
        const val PASSWORD = "password"
        const val NAME = "name"
    }
}
