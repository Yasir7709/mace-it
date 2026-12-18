import Foundation

extension GenerationController {
    /// Which workflow template (app fix › Workflows) a picture job uses.
    static func devKind(plan: PCPlan, r: PCRequest) -> DevJobKind {
        if plan.turbo != nil { return .zImage }
        if plan.qwenGenerate { return .qwenGenerate }
        if plan.qwenInstruction != nil { return .qwenEdit }
        if r.chatExtra?.avatarBatch == true { return .avatar }
        if plan.chatImg2img { return .chatEdit }
        if r.chatExtra?.isChat == true { return .chatPicture }
        if r.input != nil { return r.isExtend ? .extend : .edit }
        return .textToImage
    }
}
