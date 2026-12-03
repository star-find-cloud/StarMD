package dev.starmd.app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.system.Os
import android.util.Base64
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class AndroidCredentialStore(private val context: Context) : MethodChannel.MethodCallHandler {
    companion object {
        private const val ALIAS = "starmd.credentials.v1"
        private const val PROVIDER = "AndroidKeyStore"
        private const val CIPHER = "AES/GCM/NoPadding"
        private const val IV_BYTES = 12
        private const val TAG_BITS = 128
        private const val MAX_BYTES = 2560
        private const val MAX_SUBSCRIPTION_BYTES = 256 * 1024
        private val referencePattern = Regex("v1\\.[A-Za-z0-9._-]+")
        private val lock = Any()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "oauthLockDirectory" -> {
                    result.success(File(context.noBackupFilesDir, "oauth-locks").absolutePath)
                    return
                }
                "read", "write", "delete" -> Unit
                else -> {
                    result.notImplemented()
                    return
                }
            }
            val reference = call.argument<String>("key")
            require(reference != null && reference.length <= 4096 && referencePattern.matches(reference))
            val scope = reference.toByteArray(Charsets.UTF_8)
            val maxBytes = if (reference.startsWith("v1.chatgpt.")) MAX_SUBSCRIPTION_BYTES else MAX_BYTES
            val digest = MessageDigest.getInstance("SHA-256").digest(scope)
            val name = Base64.encodeToString(digest, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
            val file = File(context.noBackupFilesDir, "credential-v1-$name")
            val reply = synchronized(lock) {
                when (call.method) {
                    "read" -> if (file.exists()) decrypt(file, scope, maxBytes) else null
                    "write" -> {
                        val bytes = requireNotNull(call.argument<ByteArray>("value"))
                        if (bytes.size > maxBytes) {
                            result.error("too_large", null, null)
                            return
                        }
                        encrypt(file, scope, bytes)
                        null
                    }
                    else -> {
                        // A process killed before rename can leave a ciphertext staging file.
                        val pending = stagingFile(file)
                        check(!pending.exists() || pending.delete())
                        check(!file.exists() || file.delete())
                        null
                    }
                }
            }
            result.success(reply)
        } catch (_: Exception) {
            result.error("unavailable", null, null)
        }
    }

    private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance(PROVIDER).apply { load(null) }
        (store.getKey(ALIAS, null) as SecretKey?)?.let { return it }
        check(create)
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER)
        generator.init(KeyGenParameterSpec.Builder(
            ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build())
        return generator.generateKey()
    }

    private fun encrypt(file: File, scope: ByteArray, bytes: ByteArray) {
        val cipher = Cipher.getInstance(CIPHER)
        cipher.init(Cipher.ENCRYPT_MODE, key(create = true))
        cipher.updateAAD(scope)
        val iv = cipher.iv
        check(iv.size == IV_BYTES)
        val ciphertext = cipher.doFinal(bytes)
        // Replace only after the entire authenticated record has reached disk.
        val pending = stagingFile(file)
        try {
            pending.outputStream().use {
                it.write(iv)
                it.write(ciphertext)
                it.fd.sync()
            }
            Os.rename(pending.path, file.path)
        } finally {
            pending.delete()
        }
    }

    private fun stagingFile(file: File) = File(file.parentFile, file.name + ".tmp")

    private fun decrypt(file: File, scope: ByteArray, maxBytes: Int): ByteArray {
        val overhead = IV_BYTES + TAG_BITS / 8
        check(file.length() in overhead.toLong()..(overhead + maxBytes).toLong())
        val record = file.readBytes()
        val cipher = Cipher.getInstance(CIPHER)
        cipher.init(Cipher.DECRYPT_MODE, key(create = false), GCMParameterSpec(TAG_BITS, record, 0, IV_BYTES))
        cipher.updateAAD(scope)
        return cipher.doFinal(record, IV_BYTES, record.size - IV_BYTES)
    }
}
