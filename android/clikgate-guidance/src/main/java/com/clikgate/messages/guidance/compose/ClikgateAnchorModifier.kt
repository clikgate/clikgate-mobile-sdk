package com.clikgate.messages.guidance.compose

import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.node.CompositionLocalConsumerModifierNode
import androidx.compose.ui.node.GlobalPositionAwareModifierNode
import androidx.compose.ui.node.currentValueOf
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.platform.InspectorInfo
import com.clikgate.messages.guidance.internal.Anchors

/**
 * Marks this element as one your team may point a tooltip, spotlight or coach mark at, under a stable [name]
 * (lowercase letters, digits and `_`, starting with a letter, at most 60). Only the name and where the element is
 * on screen are used: nothing it shows is read.
 */
public fun Modifier.clikgateAnchor(name: String): Modifier = this then AnchorElement(name)

private class AnchorElement(private val name: String) : ModifierNodeElement<AnchorNode>() {
    override fun create(): AnchorNode = AnchorNode(name)

    override fun update(node: AnchorNode) {
        if (node.name != name) {
            node.leave()
            node.name = name
        }
    }

    override fun InspectorInfo.inspectableProperties() {
        this.name = "clikgateAnchor"
    }

    override fun equals(other: Any?): Boolean = other is AnchorElement && other.name == name

    override fun hashCode(): Int = name.hashCode()
}

private class AnchorNode(var name: String) : Modifier.Node(), GlobalPositionAwareModifierNode, CompositionLocalConsumerModifierNode {
    private val key = Any()

    override fun onGloballyPositioned(coordinates: LayoutCoordinates) {
        if (!coordinates.isAttached) return leave()
        val r = coordinates.boundsInWindow()
        Anchors.place(key, name, currentValueOf(LocalView).rootView, r.left.toInt(), r.top.toInt(), r.right.toInt(), r.bottom.toInt())
    }

    override fun onDetach() = leave()

    fun leave() {
        Anchors.remove(key)
    }
}
