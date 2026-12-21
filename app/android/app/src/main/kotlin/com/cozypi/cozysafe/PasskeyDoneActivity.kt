package com.cozypi.cozysafe

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import androidx.annotation.RequiresApi
import androidx.credentials.GetCredentialResponse
import androidx.credentials.PublicKeyCredential
import androidx.credentials.provider.PendingIntentHandler

/// The line of one passkey in Android's sheet, tapped: hands back the sign-in it carries,
/// signed when the vault was open (AutofillActivity, MODE_PASSKEY_GET). No vault, no page.
@RequiresApi(34)
class PasskeyDoneActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val json = intent.getStringExtra(RESPONSE)
        if (json == null) {
            setResult(RESULT_CANCELED)
            return finish()
        }
        val result = Intent()
        PendingIntentHandler.setGetCredentialResponse(result, GetCredentialResponse(PublicKeyCredential(json)))
        setResult(RESULT_OK, result)
        finish()
    }

    companion object {
        const val RESPONSE = "response"
    }
}
