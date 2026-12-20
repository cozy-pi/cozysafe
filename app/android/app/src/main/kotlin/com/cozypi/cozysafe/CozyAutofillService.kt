package com.cozypi.cozysafe

import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Intent
import android.os.Build
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.SaveCallback
import android.service.autofill.SaveRequest
import android.text.InputType
import android.view.View
import android.view.autofill.AutofillId
import android.widget.RemoteViews
import androidx.annotation.RequiresApi

/// Android's Autofill service (lib/autofill.dart, owner 2026-12-20). A login field offers
/// one line, "Cozy Safe"; nothing about the vault is read here. Tapping it opens
/// AutofillActivity, which unlocks with the fingerprint and fills only the login picked.
/// Nothing is ever saved from other apps (no SaveInfo).
@RequiresApi(26)
class CozyAutofillService : AutofillService() {
    override fun onFillRequest(request: FillRequest, cancel: CancellationSignal, callback: FillCallback) {
        val structure = request.fillContexts.lastOrNull()?.structure ?: return callback.onSuccess(null)
        val found = Fields()
        for (i in 0 until structure.windowNodeCount) walk(structure.getWindowNodeAt(i).rootViewNode, found)
        val password = found.password ?: return callback.onSuccess(null)
        // Not our own fields: the vault fills itself.
        val pkg = structure.activityComponent?.packageName ?: ""
        if (pkg == packageName) return callback.onSuccess(null)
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
        val response = FillResponse.Builder()
            .setAuthentication(ids.toTypedArray(), sender, line)
            .build()
        callback.onSuccess(response)
    }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) = callback.onSuccess()

    private class Fields {
        var username: AutofillId? = null
        var password: AutofillId? = null
        var webDomain: String? = null
        var lastText: AutofillId? = null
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
            when {
                isPassword && !htmlAuto.contains("new-password") -> {
                    if (f.password == null) {
                        f.password = id
                        // The text field just before the password, when nothing named it.
                        if (f.username == null) f.username = f.lastText
                    }
                }
                isUser && f.username == null && f.password == null -> f.username = id
                else -> if (f.password == null) f.lastText = id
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
