import Foundation

/// Z-Image Turbo / Krea 2 Turbo img2img (Edit Picture, painted area, Extend): the same
/// UNET / CLIP / VAE loaders as their text-to-image job, never CheckpointLoaderSimple.
extension TurboModel {
    /// Edits use only core ComfyUI nodes on top of the text-to-image ones (LoadImage,
    /// VAEEncode, SetLatentNoiseMask, LoadImageMask), so the same check applies.
    func editMissingMessage(_ l: ComfyLists) -> String? {
        missingMessage(l)
    }

    /// LoadImage → VAEEncode (its own VAE) → (SetLatentNoiseMask) → KSampler (denoise =
    /// strength) → VAEDecode → SaveImage. `width` / `height` = the uploaded picture's size.
    func editGraph(lists l: ComfyLists, prompt: String, image: String, mask: String?, width: Int, height: Int,
                   seed: UInt32, denoise: Double) -> [String: Any]? {
        guard let u = unet(l), let c = clip(l), let v = vae(l) else { return nil }
        var g: [String: Any] = [:]
        g["1"] = ["class_type": "UNETLoader", "inputs": ["unet_name": u, "weight_dtype": "default"]]
        g["2"] = ["class_type": "CLIPLoader", "inputs": ["clip_name": c, "type": clipType]]
        g["3"] = ["class_type": "VAELoader", "inputs": ["vae_name": v]]
        var model: [Any] = ["1", 0]
        if self == .zImage {
            g["4"] = ["class_type": "ModelSamplingAuraFlow", "inputs": ["shift": 3, "model": ["1", 0] as [Any]] as [String: Any]]
            model = ["4", 0]
        }
        g["5"] = ["class_type": "CLIPTextEncode", "inputs": ["text": prompt, "clip": ["2", 0] as [Any]] as [String: Any]]
        g["6"] = ["class_type": "CLIPTextEncode", "inputs": ["text": "", "clip": ["2", 0] as [Any]] as [String: Any]]
        g["20"] = ["class_type": "LoadImage", "inputs": ["image": image]]
        // The upload is already at this size; ImageScale keeps it exact (multiples of 64).
        g["25"] = ["class_type": "ImageScale", "inputs": ["upscale_method": "lanczos", "width": width, "height": height,
                                                          "crop": "disabled", "image": ["20", 0] as [Any]] as [String: Any]]
        g["22"] = ["class_type": "VAEEncode", "inputs": ["pixels": ["25", 0] as [Any], "vae": ["3", 0] as [Any]] as [String: Any]]
        var latent: [Any] = ["22", 0]
        if let m = mask {
            g["21"] = ["class_type": "LoadImageMask", "inputs": ["image": m, "channel": "red"]]
            g["23"] = ["class_type": "SetLatentNoiseMask",
                       "inputs": ["samples": ["22", 0] as [Any], "mask": ["21", 0] as [Any]] as [String: Any]]
            latent = ["23", 0]
        }
        g["8"] = ["class_type": "KSampler",
                  "inputs": ["seed": Int(seed), "steps": steps, "cfg": 1, "sampler_name": sampler, "scheduler": scheduler,
                             "denoise": min(1, max(0.05, denoise)), "model": model, "positive": ["5", 0] as [Any],
                             "negative": ["6", 0] as [Any], "latent_image": latent] as [String: Any]]
        g["9"] = ["class_type": "VAEDecode", "inputs": ["samples": ["8", 0] as [Any], "vae": ["3", 0] as [Any]] as [String: Any]]
        g["10"] = ["class_type": "SaveImage", "inputs": ["filename_prefix": "MaceItAI", "images": ["9", 0] as [Any]] as [String: Any]]
        return g
    }
}
