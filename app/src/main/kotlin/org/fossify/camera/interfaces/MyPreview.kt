package org.fossify.camera.interfaces

import org.fossify.camera.models.CameraMode

interface MyPreview {

    fun getCameraMode(): CameraMode

    fun setFlashlightState(state: Int)

    fun toggleFrontBackCamera()

    fun handleFlashlightClick()

    fun tryTakePicture()

    fun toggleRecording()

    fun initPhotoMode()

    fun initVideoMode()

    fun initQrMode()

    fun showChangeResolution()
}
