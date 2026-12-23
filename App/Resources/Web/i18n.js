'use strict';

// The page's texts (CONCEPT.md "Languages"): the browser's preferred language picks the table,
// English when none of them is supported. index.html carries the English texts and names a key per
// element (data-i18n for its text, data-i18n-placeholder); app.js asks t(key). Every key exists in
// every language, with the same {placeholders} (WebTranslationTests).
const SPI18n = (() => {
  const texts = {
    en: {
      connecting: 'Connecting…',
      notReadyTitle: 'Not ready yet',
      notReady: 'The owner of this Mac still has to set a password in the shareparty menu bar app. Try again once that is done.',
      tryAgain: 'Try again',
      logIn: 'Log in',
      logOut: 'Log out',
      password: 'Password',
      deviceName: 'This device’s name',
      optional: '(optional)',
      deviceNameExample: 'e.g. Work laptop',
      unlockHint: 'Enter your password again to unlock encrypted content.',
      unlockFailed: 'Logged in, but the encrypted content could not be unlocked.',
      tooManyAttempts: 'Too many attempts. Wait a moment and try again.',
      wrongPassword: 'Wrong password.',
      shareText: 'Share text',
      textForMac: 'Some text for the Mac',
      share: 'Share',
      uploadFile: 'Upload a file',
      upload: 'Upload',
      orDrag: 'or drag files anywhere onto this page',
      dropToAttach: 'Drop to attach',
      uploaded: 'Uploaded “{name}”',
      tooLarge: 'That file is too large.',
      uploadFailed: 'Upload failed.',
      encryptLimit: 'This browser can only encrypt uploads up to 200 MB. Use Edge or Chrome for larger files.',
      cannotStream: 'This browser can’t stream the encrypted download.',
      activity: 'Activity',
      activityFailed: 'Could not load activity.',
      kindText: 'text',
      kindUpload: 'upload',
      kindFileRef: 'file',
      withdrawn: 'withdrawn',
      cannotDecrypt: '[could not decrypt]',
      copy: 'Copy',
      copied: 'Copied',
      download: 'Download',
      delete: 'Delete',
    },
    de: {
      connecting: 'Verbinde …',
      notReadyTitle: 'Noch nicht bereit',
      notReady: 'Auf diesem Mac muss erst noch ein Passwort in der Menüleisten-App shareparty festgelegt werden. Versuche es danach noch einmal.',
      tryAgain: 'Erneut versuchen',
      logIn: 'Anmelden',
      logOut: 'Abmelden',
      password: 'Passwort',
      deviceName: 'Name dieses Geräts',
      optional: '(optional)',
      deviceNameExample: 'z. B. Arbeitslaptop',
      unlockHint: 'Gib dein Passwort noch einmal ein, um die verschlüsselten Inhalte zu entsperren.',
      unlockFailed: 'Angemeldet, aber die verschlüsselten Inhalte ließen sich nicht entsperren.',
      tooManyAttempts: 'Zu viele Versuche. Warte einen Moment und versuche es noch einmal.',
      wrongPassword: 'Falsches Passwort.',
      shareText: 'Text teilen',
      textForMac: 'Text für den Mac',
      share: 'Teilen',
      uploadFile: 'Datei hochladen',
      upload: 'Hochladen',
      orDrag: 'oder Dateien irgendwo auf diese Seite ziehen',
      dropToAttach: 'Zum Anhängen loslassen',
      uploaded: '„{name}“ hochgeladen',
      tooLarge: 'Die Datei ist zu groß.',
      uploadFailed: 'Hochladen fehlgeschlagen.',
      encryptLimit: 'Dieser Browser kann nur Dateien bis 200 MB verschlüsselt hochladen. Nimm für größere Dateien Edge oder Chrome.',
      cannotStream: 'Dieser Browser kann die verschlüsselte Datei nicht herunterladen.',
      activity: 'Aktivität',
      activityFailed: 'Die Aktivität konnte nicht geladen werden.',
      kindText: 'Text',
      kindUpload: 'Upload',
      kindFileRef: 'Datei',
      withdrawn: 'zurückgezogen',
      cannotDecrypt: '[nicht entschlüsselbar]',
      copy: 'Kopieren',
      copied: 'Kopiert',
      download: 'Herunterladen',
      delete: 'Löschen',
    },
  };

  /// The first supported language of a list like navigator.languages ("de-AT" counts as "de").
  function pick(languages) {
    for (const tag of languages || []) {
      const language = String(tag).toLowerCase().split('-')[0];
      if (Object.hasOwn(texts, language)) return language;
    }
    return 'en';
  }

  const language = pick(typeof navigator === 'undefined' ? [] : (navigator.languages || [navigator.language]));

  function t(key, values = {}) {
    return texts[language][key].replace(/\{(\w+)\}/g, (_, name) => values[name] ?? '');
  }

  /// Puts the texts into the page. Only textContent and attributes, never markup.
  function apply(root) {
    root.documentElement.lang = language;
    for (const node of root.querySelectorAll('[data-i18n]')) node.textContent = t(node.dataset.i18n);
    for (const node of root.querySelectorAll('[data-i18n-placeholder]')) node.placeholder = t(node.dataset.i18nPlaceholder);
    root.body.dataset.dropHint = t('dropToAttach'); // shown by style.css while a file is dragged
  }

  return { texts, pick, language, t, apply };
})();
