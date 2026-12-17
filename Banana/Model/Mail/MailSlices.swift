#if !BANANA_PUBLIC
import Foundation

enum MailSlices {

    static func migrations() -> MailMigrations {
        var migrations = MailMigrations()
        MailIndexSchema.register(in: &migrations.index)
        MailLocalSearchSchema.register(in: &migrations.index)
        MailActionIndex.register(in: &migrations.index)
        MailLabelCatalog.register(in: &migrations.index)
        MailVerificationIndex.register(in: &migrations.index)
        MailSyncFill.register(in: &migrations.index)
        MailLegacySchema.registerIndex(in: &migrations.index)
        MailCloudFeedIndex.register(in: &migrations.index)
        MailBodySearchSchema.registerIndex(in: &migrations.index)
        MailCorrespondents.register(in: &migrations.index)
        MailIndexSchema.registerSenderRecovery(in: &migrations.index)
        MailLocalSearchSchema.registerNewestFirst(in: &migrations.index)
        MailBlobSchema.register(in: &migrations.blobs)
        MailBodySearchSchema.register(in: &migrations.search)
        MailRankedSchema.register(in: &migrations)
        MailCloudText.register(in: &migrations)
        return migrations
    }

    #if DEBUG || MAIL_FIXTURES
    static let hostileMessageSets: [() -> [(name: String, json: String)]] = [
        { MailHostileMessages.senderAndHeaderSet },
    ]
    #endif
}

#endif
