package com.clikgate.messages.testkit

import android.app.Activity
import android.app.Application
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.view.View
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import java.lang.ref.Reference
import java.lang.reflect.Modifier
import java.util.IdentityHashMap

/**
 * Finds screens and views the module still holds. It walks everything reachable from the module's own long-lived
 * objects (the runtime, the safety state, the threads and what is waiting on the main thread for the module),
 * through the module's own classes and standard collections, and reports every [Activity] or [View] it reaches by
 * a strong reference. Weak references are not followed: holding a screen weakly is allowed, holding it strongly
 * after it closed is a leak.
 */
internal object LeakCheck {
    fun screensHeld(): List<String> {
        val found = ArrayList<String>()
        val seen = IdentityHashMap<Any, Boolean>()
        val roots: List<Pair<String, Any>> = listOf(
            "MessagesRuntime" to MessagesRuntime, "Safety" to Safety, "Guard" to Guard,
            "MessageThreads" to MessageThreads, "MainBudget" to MainBudget,
        )
        for ((name, root) in roots) walk(root, name, seen, found, 0)
        for (task in pendingMainTasks()) walk(task, "main thread task", seen, found, 0)
        return found
    }

    /** The module's own tasks waiting on the main thread. */
    private fun pendingMainTasks(): List<Any> {
        val out = ArrayList<Any>()
        try {
            val handlerField = MessageThreads::class.java.getDeclaredField("mainHandler").apply { isAccessible = true }
            val ours = handlerField.get(MessageThreads) as Handler
            val queue = Looper.getMainLooper().queue
            val head = queue.javaClass.getDeclaredField("mMessages").apply { isAccessible = true }
            val next = Message::class.java.getDeclaredField("next").apply { isAccessible = true }
            var m = head.get(queue) as Message?
            var guard = 0
            while (m != null && guard++ < 10_000) {
                if (m.target === ours) m.callback?.let(out::add)
                m = next.get(m) as Message?
            }
        } catch (_: Throwable) {
        }
        return out
    }

    private fun walk(obj: Any?, path: String, seen: IdentityHashMap<Any, Boolean>, found: ArrayList<String>, depth: Int) {
        if (obj == null || depth > 40 || seen.put(obj, true) != null) return
        when (obj) {
            is Activity -> { found.add("$path -> ${obj.javaClass.simpleName}"); return }
            is View -> { found.add("$path -> ${obj.javaClass.simpleName}"); return }
            is Application, is Reference<*>, is Class<*>, is String, is Number, is Boolean, is Thread, is ClassLoader -> return
            is Map<*, *> -> { for ((k, v) in snapshot { obj.entries.map { it.key to it.value } }) { walk(k, "$path{key}", seen, found, depth + 1); walk(v, "$path{}", seen, found, depth + 1) }; return }
            is Iterable<*> -> { for (item in snapshot { obj.toList() }) walk(item, "$path[]", seen, found, depth + 1); return }
            is Array<*> -> { for (item in obj) walk(item, "$path[]", seen, found, depth + 1); return }
        }
        val name = obj.javaClass.name
        // Only the module's own objects are opened up (and Kotlin's function and reference holders)
        if (!name.startsWith("com.clikgate.") && !name.startsWith("kotlin.")) return
        var type: Class<*>? = obj.javaClass
        while (type != null && type != Any::class.java) {
            if (type.name.startsWith("android.") || type.name.startsWith("androidx.") || type.name.startsWith("java.")) break
            for (field in type.declaredFields) {
                if (Modifier.isStatic(field.modifiers) || field.type.isPrimitive) continue
                val value = try {
                    field.isAccessible = true
                    field.get(obj)
                } catch (_: Throwable) {
                    null
                }
                walk(value, "$path.${field.name}", seen, found, depth + 1)
            }
            type = type.superclass
        }
    }

    private fun <T> snapshot(read: () -> List<T>): List<T> = try {
        read()
    } catch (_: Throwable) {
        emptyList()
    }
}
