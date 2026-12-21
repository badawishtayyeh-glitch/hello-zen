// All the text shown on screen, in both languages.
// To add a new piece of text: add the same key to BOTH "en" and "ar".
// TypeScript will show an error if a key is missing from one language.

export type Language = 'en' | 'ar'

const en = {
  appName: 'Hello-Zen',
  comingSoon: 'Coming soon',
  tagline: 'Restaurant management, made calm.',
  switchLanguage: 'العربية',
  supabaseConfigured: 'Supabase settings found',
  supabaseMissing: 'Supabase settings not set yet (see README)',
  loading: 'Loading…',
  somethingWentWrong: 'Something went wrong. Please try again.',
  tryAgain: 'Try again',

  // Sign in
  signInTitle: 'Sign in',
  email: 'Email',
  password: 'Password',
  signIn: 'Sign in',
  signingIn: 'Signing in…',
  forgotPassword: 'Forgot password?',
  wrongEmailOrPassword: 'The email or password is incorrect.',
  accountBlocked: 'This account is blocked. Please contact your manager.',
  emailNotConfirmed: 'Please confirm your email first, using the link we sent you.',
  inviteOnly: 'Hello-Zen accounts are created by invitation from your manager.',
  signOut: 'Sign out',

  // Forgot password
  forgotTitle: 'Reset your password',
  forgotHelp: 'Enter your email and we will send you a link to choose a new password.',
  sendLink: 'Send link',
  sending: 'Sending…',
  linkSent: 'If an account exists for this email, a link is on its way. Check your inbox.',
  backToSignIn: 'Back to sign in',

  // Set password (invite and recovery links)
  setPasswordTitleInvite: 'Welcome! Choose your password',
  setPasswordTitleRecovery: 'Choose a new password',
  newPassword: 'New password',
  confirmPassword: 'Repeat the password',
  passwordRules: 'At least 8 characters.',
  passwordTooShort: 'The password must be at least 8 characters.',
  passwordsDoNotMatch: 'The two passwords are not the same.',
  savePassword: 'Save password',
  saving: 'Saving…',

  // Two-step login
  mfaSetupTitle: 'Set up two-step login',
  mfaSetupRequired: 'Your role needs two-step login. You will need your phone each time you sign in.',
  mfaSetupOptional: 'Recommended: protect your account with a code from your phone each time you sign in.',
  mfaStep1: '1. Install an authenticator app on your phone (for example Google Authenticator or Microsoft Authenticator).',
  mfaStep2: '2. In the app, add an account and scan this code:',
  mfaCantScan: 'Can’t scan? Type this key into the app instead:',
  mfaStep3: '3. Type the 6-digit code the app shows:',
  mfaCode: '6-digit code',
  mfaWrongCode: 'That code is not correct or has expired. Try the newest code.',
  verify: 'Verify',
  verifying: 'Checking…',
  mfaVerifyTitle: 'Two-step login',
  mfaVerifyHelp: 'Open your authenticator app and type the 6-digit code for Hello-Zen.',
  mfaDone: 'Two-step login is on.',
  setUpMfa: 'Set up two-step login',
  notNow: 'Not now',

  // Workplaces
  myWorkplaces: 'My workplaces',
  chooseWorkplace: 'Choose where you want to work.',
  noWorkplaces: 'You do not have any role yet. When your manager invites you, it will appear here.',
  invitesAccepted: 'New role added from your invitation.',
  platform: 'Hello-Zen platform',
  current: 'Current',
  open: 'Open',
  switchWorkplace: 'Switch workplace',
  workspaceComingSoon: 'The screens for this workplace are being built. Coming in the next steps.',
  signedInAs: 'Signed in as',
}

const ar: typeof en = {
  appName: 'هلو زن',
  comingSoon: 'قريباً',
  tagline: 'إدارة المطاعم بكل هدوء.',
  switchLanguage: 'English',
  supabaseConfigured: 'تم العثور على إعدادات Supabase',
  supabaseMissing: 'لم يتم ضبط إعدادات Supabase بعد (راجع ملف README)',
  loading: 'جارٍ التحميل…',
  somethingWentWrong: 'حدث خطأ ما. يرجى المحاولة مرة أخرى.',
  tryAgain: 'حاول مرة أخرى',

  signInTitle: 'تسجيل الدخول',
  email: 'البريد الإلكتروني',
  password: 'كلمة المرور',
  signIn: 'دخول',
  signingIn: 'جارٍ الدخول…',
  forgotPassword: 'نسيت كلمة المرور؟',
  wrongEmailOrPassword: 'البريد الإلكتروني أو كلمة المرور غير صحيحة.',
  accountBlocked: 'هذا الحساب محظور. يرجى التواصل مع مديرك.',
  emailNotConfirmed: 'يرجى تأكيد بريدك الإلكتروني أولاً من خلال الرابط الذي أرسلناه لك.',
  inviteOnly: 'يتم إنشاء حسابات هلو زن عن طريق دعوة من مديرك.',
  signOut: 'تسجيل الخروج',

  forgotTitle: 'إعادة تعيين كلمة المرور',
  forgotHelp: 'أدخل بريدك الإلكتروني وسنرسل لك رابطاً لاختيار كلمة مرور جديدة.',
  sendLink: 'إرسال الرابط',
  sending: 'جارٍ الإرسال…',
  linkSent: 'إذا كان هناك حساب بهذا البريد، فالرابط في الطريق إليك. تفقّد بريدك.',
  backToSignIn: 'العودة إلى تسجيل الدخول',

  setPasswordTitleInvite: 'أهلاً بك! اختر كلمة المرور',
  setPasswordTitleRecovery: 'اختر كلمة مرور جديدة',
  newPassword: 'كلمة المرور الجديدة',
  confirmPassword: 'أعد كتابة كلمة المرور',
  passwordRules: '8 أحرف على الأقل.',
  passwordTooShort: 'يجب أن تتكون كلمة المرور من 8 أحرف على الأقل.',
  passwordsDoNotMatch: 'كلمتا المرور غير متطابقتين.',
  savePassword: 'حفظ كلمة المرور',
  saving: 'جارٍ الحفظ…',

  mfaSetupTitle: 'إعداد الدخول بخطوتين',
  mfaSetupRequired: 'دورك يتطلب الدخول بخطوتين. ستحتاج هاتفك في كل مرة تسجّل فيها الدخول.',
  mfaSetupOptional: 'ننصح بحماية حسابك برمز من هاتفك في كل مرة تسجّل فيها الدخول.',
  mfaStep1: '1. ثبّت تطبيق مصادقة على هاتفك (مثل Google Authenticator أو Microsoft Authenticator).',
  mfaStep2: '2. في التطبيق، أضف حساباً وامسح هذا الرمز:',
  mfaCantScan: 'لا يمكنك المسح؟ اكتب هذا المفتاح في التطبيق بدلاً من ذلك:',
  mfaStep3: '3. اكتب الرمز المكوّن من 6 أرقام الظاهر في التطبيق:',
  mfaCode: 'رمز من 6 أرقام',
  mfaWrongCode: 'الرمز غير صحيح أو انتهت صلاحيته. جرّب أحدث رمز.',
  verify: 'تحقّق',
  verifying: 'جارٍ التحقق…',
  mfaVerifyTitle: 'الدخول بخطوتين',
  mfaVerifyHelp: 'افتح تطبيق المصادقة واكتب الرمز المكوّن من 6 أرقام الخاص بهلو زن.',
  mfaDone: 'تم تفعيل الدخول بخطوتين.',
  setUpMfa: 'إعداد الدخول بخطوتين',
  notNow: 'ليس الآن',

  myWorkplaces: 'أماكن عملي',
  chooseWorkplace: 'اختر المكان الذي تريد العمل فيه.',
  noWorkplaces: 'ليس لديك أي دور بعد. عندما يدعوك مديرك سيظهر هنا.',
  invitesAccepted: 'تمت إضافة دور جديد من دعوتك.',
  platform: 'منصة هلو زن',
  current: 'الحالي',
  open: 'فتح',
  switchWorkplace: 'تغيير مكان العمل',
  workspaceComingSoon: 'شاشات مكان العمل هذا قيد الإنشاء، وستأتي في الخطوات القادمة.',
  signedInAs: 'تم الدخول باسم',
}

export type TranslationKey = keyof typeof en

export const translations: Record<Language, typeof en> = { en, ar }

// Arabic is written right-to-left (rtl); English left-to-right (ltr).
export const direction: Record<Language, 'ltr' | 'rtl'> = { en: 'ltr', ar: 'rtl' }
