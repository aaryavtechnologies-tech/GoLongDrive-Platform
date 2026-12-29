package com.golongdrive.driver

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Keeps the background refresh credential encrypted with this install's key. */
object RideAlertSecrets {
    private const val ALIAS = "golongdrive_ride_alert_refresh"
    private const val REFRESH = "refresh_secret"
    private const val ACCESS = "access_token"

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getKey(ALIAS, null) as? SecretKey
        if (existing != null) return existing
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true).build())
        }.generateKey()
    }

    fun setAccess(context: Context, token: String) {
        context.getSharedPreferences(RideAlertService.PREFS, Context.MODE_PRIVATE)
            .edit().putString(ACCESS, token).apply()
    }

    fun access(context: Context): String? =
        context.getSharedPreferences(RideAlertService.PREFS, Context.MODE_PRIVATE)
            .getString(ACCESS, null)

    fun setRefresh(context: Context, token: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val content = cipher.iv + cipher.doFinal(token.toByteArray(Charsets.UTF_8))
        context.getSharedPreferences(RideAlertService.PREFS, Context.MODE_PRIVATE)
            .edit().putString(REFRESH, Base64.encodeToString(content, Base64.NO_WRAP)).apply()
    }

    fun refresh(context: Context): String? {
        return try {
            val encoded = context.getSharedPreferences(RideAlertService.PREFS, Context.MODE_PRIVATE)
                .getString(REFRESH, null) ?: return null
            val data = Base64.decode(encoded, Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, data.copyOfRange(0, 12)))
            String(cipher.doFinal(data.copyOfRange(12, data.size)), Charsets.UTF_8)
        } catch (_: Exception) { null }
    }

    fun clear(context: Context) {
        context.getSharedPreferences(RideAlertService.PREFS, Context.MODE_PRIVATE)
            .edit().remove(ACCESS).remove(REFRESH).apply()
    }
}
