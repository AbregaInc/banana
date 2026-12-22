# Email enrollment for the production launch

The service accepts an optional boolean `enrollEmail` on the Google authorization code exchange. Set it only after a person requested Mail and authorized Gmail modification. Calendar-only clients and identity sign-in work as before. The service verifies the scopes returned by Google and requires a usable link and compatible registered devices.

Enrollment is closed by default. Leave `MAIL_ENROLLMENT` unset on Beta. Use a dedicated, authorized review account with a normal Mail grant for App Review. Keep the public launch on manual release on both platforms.

After explicit production approval, set the production deployment binding `MAIL_ENROLLMENT` to `open` in the coordinated release window. Use a persistent deployment binding, independent of the app archive. Check an isolated new signup and Calendar upgrade. Confirm the account gets only Email and that declining access preserves Calendar. Verify Gmail push independently using the push setup guide.

Closing enrollment prevents additional grants. Existing grants keep their expiry and revocation behavior. Changing the binding never deletes user data, revokes an existing grant or cancels queued sends. Do not replay uncertain sends during recovery.
