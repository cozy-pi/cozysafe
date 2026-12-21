package com.cozypi.cozysafe

import android.app.PendingIntent
import android.content.Intent
import android.os.CancellationSignal
import android.os.OutcomeReceiver
import androidx.annotation.RequiresApi
import androidx.credentials.exceptions.ClearCredentialException
import androidx.credentials.exceptions.CreateCredentialException
import androidx.credentials.exceptions.CreateCredentialUnknownException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.provider.AuthenticationAction
import androidx.credentials.provider.BeginCreateCredentialRequest
import androidx.credentials.provider.BeginCreateCredentialResponse
import androidx.credentials.provider.BeginCreatePublicKeyCredentialRequest
import androidx.credentials.provider.BeginGetCredentialRequest
import androidx.credentials.provider.BeginGetCredentialResponse
import androidx.credentials.provider.BeginGetPublicKeyCredentialOption
import androidx.credentials.provider.CreateEntry
import androidx.credentials.provider.CredentialProviderService
import androidx.credentials.provider.ProviderClearCredentialStateRequest

/// Cozy Safe as a passkey provider (Android 14+, lib/passkey_flow.dart). Like the Autofill
/// service it never opens a vault: it answers with one line, "Cozy Safe", whose tap opens
/// AutofillActivity in its own process. Making a passkey asks there where it goes; signing
/// in opens the vault first (an authentication action), and the passkeys for the site then
/// come back signed, each its own line in Android's sheet (PasskeyDoneActivity).
@RequiresApi(34)
class CozyCredentialService : CredentialProviderService() {
    private val label get() = applicationInfo.loadLabel(packageManager).toString()

    override fun onBeginCreateCredentialRequest(
        request: BeginCreateCredentialRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<BeginCreateCredentialResponse, CreateCredentialException>,
    ) {
        if (request !is BeginCreatePublicKeyCredentialRequest) {
            return callback.onError(CreateCredentialUnknownException())
        }
        val entry = CreateEntry(label, open(AutofillActivity.MODE_PASSKEY_CREATE, CREATE))
        callback.onResult(BeginCreateCredentialResponse(createEntries = listOf(entry)))
    }

    override fun onBeginGetCredentialRequest(
        request: BeginGetCredentialRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<BeginGetCredentialResponse, GetCredentialException>,
    ) {
        // Passwords are the Autofill service's; only passkeys here.
        if (request.beginGetCredentialOptions.none { it is BeginGetPublicKeyCredentialOption }) {
            return callback.onResult(BeginGetCredentialResponse())
        }
        val unlock = AuthenticationAction(label, open(AutofillActivity.MODE_PASSKEY_GET, GET))
        callback.onResult(BeginGetCredentialResponse(authenticationActions = listOf(unlock)))
    }

    override fun onClearCredentialStateRequest(
        request: ProviderClearCredentialStateRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<Void?, ClearCredentialException>,
    ) {
        callback.onResult(null)
    }

    /// Mutable: Android adds the request to it before it starts the page.
    private fun open(mode: String, code: Int): PendingIntent = PendingIntent.getActivity(
        this,
        code,
        Intent(this, AutofillActivity::class.java).putExtra(AutofillActivity.MODE, mode),
        PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    companion object {
        private const val CREATE = 41
        private const val GET = 42
    }
}
