from pathlib import Path


def presentation_sources(root: Path) -> list[Path]:
    ui = root / 'Banana/Model/MailUI/Pure'
    return [
        root / 'Banana/Model/Mail/MailContract.swift', root / 'Banana/Model/Mail/MailRowRules.swift',
        root / 'tools/mail-display-tests/OfflineSource.swift',
        ui / 'MailActions.swift', ui / 'MailToastText.swift', ui / 'MailRowDisplay.swift',
        ui / 'MailScheduleCopy.swift', ui / 'MailFace.swift', ui / 'MailPictureLoader.swift',
        ui / 'MailSenderImages.swift',
    ]
