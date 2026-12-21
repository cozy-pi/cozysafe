package com.cozypi.cozysafe

import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Intent
import android.os.Build
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.Dataset
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.SaveCallback
import android.service.autofill.SaveInfo
import android.service.autofill.SaveRequest
import android.text.InputType
import android.view.View
import android.view.autofill.AutofillId
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import java.io.File

/// Android's Autofill service (lib/autofill.dart, owner 2026-12-20). A login field offers
/// one line, "Cozy Safe"; nothing about the vault is read here. Tapping it opens
/// AutofillActivity, which unlocks with the fingerprint and fills only the login picked.
///
/// After a sign-in, Android asks "Save to Cozy Safe?" (SaveInfo, owner 2026-12-21, unless
/// turned off in the app: the "autofill-save" pref file); Save opens AutofillActivity
/// again, which unlocks with the fingerprint before anything is written.
@RequiresApi(26)
class CozyAutofillService : AutofillService() {
    @Suppress("DEPRECATION")
    override fun onFillRequest(request: FillRequest, cancel: CancellationSignal, callback: FillCallback) {
        val structure = request.fillContexts.lastOrNull()?.structure ?: return callback.onSuccess(null)
        val found = Fields()
        for (i in 0 until structure.windowNodeCount) walk(structure.getWindowNodeAt(i).rootViewNode, found)
        // Not our own fields: the vault fills itself.
        val pkg = structure.activityComponent?.packageName ?: ""
        if (pkg == packageName) return callback.onSuccess(null)
        val save = saveInfo(found)
        // A sign-up form: nothing to fill, only the new password to offer to save.
        val password = found.password
            ?: return callback.onSuccess(save?.let { FillResponse.Builder().setSaveInfo(it).build() })
        val host = siteOf(pkg, found.webDomain)
        val ids = listOfNotNull(found.username, password)
        val intent = Intent(this, AutofillActivity::class.java).apply {
            putExtra(AutofillActivity.HOST, host)
            putExtra(AutofillActivity.USER_ID, found.username)
            putExtra(AutofillActivity.PASSWORD_ID, password)
        }
        val flags = PendingIntent.FLAG_CANCEL_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
        val sender = PendingIntent.getActivity(this, request.id, intent, flags).intentSender
        val line = RemoteViews(packageName, R.layout.autofill_line).apply {
            setTextViewText(R.id.autofill_text, applicationInfo.loadLabel(packageManager).toString())
        }
        // One locked line: the activity answers with the Dataset of the login picked, which
        // Android fills at once. (A whole-response authentication must answer with a
        // FillResponse; a Dataset there is dropped.)
        val locked = Dataset.Builder(line).apply {
            for (id in ids) setValue(id, null)
            setAuthentication(sender)
        }.build()
        val response = FillResponse.Builder().addDataset(locked)
        save?.let { response.setSaveInfo(it) }
        callback.onSuccess(response.build())
    }

    /// What Android watches to ask "Save to Cozy Safe?" once the form is sent: the password
    /// (or a new one), with the account if there is one. Android 9 and later only, where
    /// Save can open the page that unlocks the vault (SaveCallback.onSuccess(IntentSender)).
    private fun saveInfo(f: Fields): SaveInfo? {
        if (Build.VERSION.SDK_INT < 28 || !offerSave()) return null
        val password = f.password ?: f.newPassword ?: return null
        val user = f.username
        val type = SaveInfo.SAVE_DATA_TYPE_PASSWORD or (if (user != null) SaveInfo.SAVE_DATA_TYPE_USERNAME else 0)
        return SaveInfo.Builder(type, arrayOf(password)).apply {
            if (user != null) setOptionalIds(arrayOf(user))
            setFlags(SaveInfo.FLAG_SAVE_ON_ALL_VIEWS_INVISIBLE)
        }.build()
    }

    /// The app's switch (Settings, Fill passwords), a pref file next to the library: on
    /// unless it says "0" (lib/autofill.dart `offerSave`).
    private fun offerSave() = try {
        File(filesDir, "autofill-save").let { !it.exists() || it.readText().trim() != "0" }
    } catch (_: Exception) {
        true
    }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        if (Build.VERSION.SDK_INT < 28) return callback.onSuccess()
        // A sign-in in two steps (account, then password) spreads over several contexts.
        var pkg = ""
        var web: String? = null
        var account = ""
        var password = ""
        for (context in request.fillContexts) {
            val structure = context.structure
            val f = Fields()
            for (i in 0 until structure.windowNodeCount) walk(structure.getWindowNodeAt(i).rootViewNode, f)
            structure.activityComponent?.packageName?.let { pkg = it }
            f.webDomain?.let { web = it }
            f.usernameValue?.trim()?.takeIf { it.isNotEmpty() }?.let { account = it }
            (f.passwordValue ?: f.newPasswordValue)?.takeIf { it.isNotEmpty() }?.let { password = it }
        }
        if (password.isEmpty() || pkg == packageName) return callback.onSuccess()
        val host = siteOf(pkg, web)
        val isWeb = host != pkg
        val intent = Intent(this, AutofillActivity::class.java).apply {
            putExtra(AutofillActivity.MODE, AutofillActivity.MODE_SAVE)
            putExtra(AutofillActivity.HOST, host)
            putExtra(AutofillActivity.WEB, isWeb)
            putExtra(AutofillActivity.ACCOUNT, account)
            putExtra(AutofillActivity.PASSWORD, password)
            if (!isWeb) appLabel(pkg)?.let { putExtra(AutofillActivity.NAME, it) }
        }
        val flags = PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE
        callback.onSuccess(PendingIntent.getActivity(this, SAVE_REQUEST, intent, flags).intentSender)
    }

    /// An app's name as the launcher shows it, for the new login's name; null when Android
    /// does not let us see the package.
    private fun appLabel(pkg: String): String? = try {
        packageManager.getApplicationLabel(packageManager.getApplicationInfo(pkg, 0)).toString()
    } catch (_: Exception) {
        null
    }

    private class Fields {
        var username: AutofillId? = null
        var password: AutofillId? = null
        var newPassword: AutofillId? = null
        var usernameValue: String? = null
        var passwordValue: String? = null
        var newPasswordValue: String? = null
        var webDomain: String? = null
        var lastText: AutofillId? = null
        var lastTextValue: String? = null
    }

    private fun walk(node: AssistStructure.ViewNode, f: Fields) {
        node.webDomain?.takeIf { it.isNotBlank() && f.webDomain == null }?.let { f.webDomain = it }
        val id = node.autofillId
        if (id != null && node.autofillType == View.AUTOFILL_TYPE_TEXT && node.visibility == View.VISIBLE) {
            val hints = node.autofillHints?.map { it.lowercase() } ?: emptyList()
            val html = node.htmlInfo
            val htmlType = html?.attributes?.firstOrNull { it.first == "type" }?.second?.lowercase()
            val htmlAuto = html?.attributes?.firstOrNull { it.first == "autocomplete" }?.second?.lowercase() ?: ""
            val words = listOfNotNull(node.idEntry, node.hint, html?.attributes?.firstOrNull { it.first == "name" }?.second)
                .joinToString(" ").lowercase()
            val variation = node.inputType and InputType.TYPE_MASK_VARIATION
            val isPassword = hints.any { it.contains("password") } || htmlType == "password" ||
                htmlAuto.contains("password") ||
                ((node.inputType and InputType.TYPE_MASK_CLASS) == InputType.TYPE_CLASS_TEXT &&
                    (variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                        variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD ||
                        variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD))
            val isUser = hints.any { it.contains("username") || it.contains("email") } ||
                htmlAuto.contains("username") || htmlAuto.contains("email") || htmlType == "email" ||
                variation == InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS ||
                variation == InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS ||
                Regex("user|login|email|e-mail|account|phone").containsMatchIn(words)
            val value = node.autofillValue?.takeIf { it.isText }?.textValue?.toString()
            when {
                isPassword && htmlAuto.contains("new-password") -> {
                    if (f.newPassword == null) {
                        f.newPassword = id
                        f.newPasswordValue = value
                        if (f.username == null) {
                            f.username = f.lastText
                            f.usernameValue = f.lastTextValue
                        }
                    }
                }
                isPassword -> {
                    if (f.password == null) {
                        f.password = id
                        f.passwordValue = value
                        // The text field just before the password, when nothing named it.
                        if (f.username == null) {
                            f.username = f.lastText
                            f.usernameValue = f.lastTextValue
                        }
                    }
                }
                isUser && f.username == null && f.password == null -> {
                    f.username = id
                    f.usernameValue = value
                }
                else -> if (f.password == null) {
                    f.lastText = id
                    f.lastTextValue = value
                }
            }
        }
        for (i in 0 until node.childCount) walk(node.getChildAt(i), f)
    }

    /// The site to match logins against. A browser's web domain is trusted, any other
    /// app is named by its package: an app could claim a bank's domain on its own fields,
    /// so only browsers' pages are matched by site (the person still picks the login).
    private fun siteOf(pkg: String, webDomain: String?): String {
        val domain = webDomain?.lowercase()?.removePrefix("www.")
        return if (domain != null && pkg in BROWSERS) domain else pkg
    }

    companion object {
        private const val SAVE_REQUEST = 0x5A7E
        val BROWSERS = setOf(
            "com.android.chrome", "com.chrome.beta", "com.chrome.dev", "com.chrome.canary",
            "org.mozilla.firefox", "org.mozilla.firefox_beta", "org.mozilla.fenix", "org.mozilla.focus",
            "com.microsoft.emmx", "com.brave.browser", "com.opera.browser", "com.opera.mini.native",
            "com.sec.android.app.sbrowser", "com.duckduckgo.mobile.android", "com.vivaldi.browser",
            "com.kiwibrowser.browser", "org.chromium.chrome", "com.google.android.apps.chrome",
            "com.coccoc.trinhduyet", "app.vanadium.browser", "org.bromite.bromite",
        )
    }
}
