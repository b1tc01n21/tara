// Short captions for Umbrel's native widget templates.
const translations = {
  de: 'Kontostand|Empfangen|Gesendet|Wallets|TARA gesperrt|Beträge verborgen|Noch kein Abgleich|Keine entsperrte Wallet|Abruf fehlgeschlagen|Kurs ausstehend|Letzte Transaktion|# Bestätigung|# Bestätigungen|Wallet|Bitcoin|Keine Wallet vorhanden|Hinzufügen',
  en: 'Balance|Received|Sent|Wallets|TARA locked|Amounts hidden|Awaiting sync|No unlocked wallets|Update unavailable|Awaiting rate|Last transaction|# confirmation|# confirmations|Wallet|Bitcoin|No wallet yet|Add wallet',
  es: 'Saldo|Recibidas|Enviadas|Carteras|TARA bloqueada|Importes ocultos|Pendiente de sincronizar|Sin carteras desbloqueadas|Error al actualizar|Sin cotización|Última transacción|# confirmación|# confirmaciones|Cartera|Bitcoin|No hay carteras|Añadir',
  fr: 'Solde|Reçues|Envoyées|Portefeuilles|TARA verrouillée|Montants masqués|En attente de synchro|Aucun portefeuille déverrouillé|Actualisation indisponible|Cours indisponible|Dernière transaction|# confirmation|# confirmations|Portefeuille|Bitcoin|Aucun portefeuille|Ajouter',
  pt: 'Saldo|Recebidas|Enviadas|Carteiras|TARA bloqueada|Valores ocultos|A aguardar sincronização|Nenhuma carteira desbloqueada|Atualização indisponível|Sem cotação|Última transação|# confirmação|# confirmações|Carteira|Bitcoin|Nenhuma carteira|Adicionar',
  ru: 'Баланс|Получено|Отправлено|Кошельки|TARA заблокирована|Суммы скрыты|Ожидается синхронизация|Нет разблокированных кошельков|Не удалось обновить|Курс недоступен|Последняя транзакция|Подтверждения · #|Подтверждения · #|Кошелёк|биткойн|Нет кошельков|Добавить',
  zh: '余额|收款|付款|钱包|TARA 已锁定|金额已隐藏|等待同步|没有已解锁的钱包|更新失败|暂无汇率|最近交易|# 次确认|# 次确认|个钱包|比特币|尚无钱包|添加',
  yue: '結餘|收款|付款|錢包|TARA 已鎖定|金額已隱藏|等候同步|冇已解鎖嘅錢包|更新失敗|暫無匯率|最近交易|# 次確認|# 次確認|個錢包|比特幣|未有錢包|新增',
  ja: '残高|受取|送金|ウォレット|TARA はロック中|金額は非表示|同期待ち|解除済みのウォレットがありません|更新できません|レート待ち|最後の取引|# 承認|# 承認|ウォレット|ビットコイン|ウォレットがありません|追加',
  id: 'Saldo|Diterima|Dikirim|Dompet|TARA terkunci|Jumlah disembunyikan|Menunggu sinkronisasi|Tidak ada dompet terbuka|Gagal memperbarui|Menunggu kurs|Transaksi terakhir|# konfirmasi|# konfirmasi|Dompet|Bitcoin|Belum ada dompet|Tambah',
  vi: 'Số dư|Đã nhận|Đã gửi|Ví|TARA đang khóa|Đã ẩn số tiền|Đang chờ đồng bộ|Không có ví đã mở khóa|Không thể cập nhật|Chờ tỷ giá|Giao dịch gần nhất|# xác nhận|# xác nhận|ví|Bitcoin|Chưa có ví|Thêm',
  tr: 'Bakiye|Alınan|Gönderilen|Cüzdanlar|TARA kilitli|Tutarlar gizli|Eşitleme bekleniyor|Açık cüzdan yok|Güncelleme başarısız|Kur bekleniyor|Son işlem|# onay|# onay|Cüzdan|Bitcoin|Henüz cüzdan yok|Ekle',
  ar: 'الرصيد|المستلمة|المرسلة|المحافظ|TARA مقفل|المبالغ مخفية|بانتظار المزامنة|لا توجد محافظ مفتوحة|تعذّر التحديث|بانتظار السعر|آخر معاملة|التأكيدات · #|التأكيدات · #|محفظة|بيتكوين|لا توجد محفظة|إضافة',
  arz: 'الرصيد|المستلمة|المرسلة|المحافظ|TARA مقفول|المبالغ مخفية|مستني المزامنة|مفيش محافظ مفتوحة|التحديث فشل|مستني السعر|آخر معاملة|التأكيدات · #|التأكيدات · #|محفظة|بيتكوين|مفيش محفظة|إضافة',
  hi: 'शेष राशि|प्राप्त|भेजे गए|वॉलेट|TARA लॉक है|राशियाँ छिपी हैं|सिंक की प्रतीक्षा|कोई अनलॉक वॉलेट नहीं|अपडेट उपलब्ध नहीं|दर की प्रतीक्षा|आखिरी लेनदेन|# पुष्टि|# पुष्टियाँ|वॉलेट|बिटकॉइन|कोई वॉलेट नहीं है|जोड़ें',
  mr: 'शिल्लक|मिळालेले|पाठवलेले|वॉलेट|TARA लॉक आहे|रकमा लपवल्या आहेत|सिंकची प्रतीक्षा|अनलॉक केलेले वॉलेट नाही|अपडेट अयशस्वी|दराची प्रतीक्षा|शेवटचा व्यवहार|# पुष्टी|# पुष्ट्या|वॉलेट|बिटकॉइन|अजून वॉलेट नाही|जोडा',
  bn: 'ব্যালেন্স|প্রাপ্ত|প্রেরিত|ওয়ালেট|TARA লক করা|পরিমাণ লুকানো|সিঙ্কের অপেক্ষায়|খোলা ওয়ালেট নেই|আপডেট ব্যর্থ|দরের অপেক্ষায়|শেষ লেনদেন|#টি নিশ্চিতকরণ|#টি নিশ্চিতকরণ|ওয়ালেট|বিটকয়েন|কোনো ওয়ালেট নেই|যোগ করুন',
  ur: 'بیلنس|موصول|ارسال|والیٹس|TARA مقفل ہے|رقوم پوشیدہ ہیں|سنک کا انتظار|کوئی کھلا والیٹ نہیں|تازہ کاری ناکام|شرح کا انتظار|آخری لین دین|تصدیقات · #|تصدیقات · #|والیٹ|بٹ کوائن|کوئی والیٹ نہیں ہے|شامل کریں',
  pnb: 'بیلنس|ملے|گھلّے|والٹ|TARA بند اے|رقماں لُکیاں نیں|سنک دی اُڈیک|کوئی کھلّا والٹ نہیں|اپ ڈیٹ نہیں ہویا|ریٹ دی اُڈیک|آخری لین دین|تصدیقاں · #|تصدیقاں · #|والٹ|بٹ کوائن|کوئی والیٹ نئیں|شامل کرو',
  te: 'నిల్వ|అందుకున్నవి|పంపినవి|వాలెట్లు|TARA లాక్ అయింది|మొత్తాలు దాచబడ్డాయి|సింక్ కోసం వేచి ఉంది|తెరిచిన వాలెట్లు లేవు|నవీకరణ విఫలమైంది|రేటు కోసం వేచి ఉంది|చివరి లావాదేవీ|# నిర్ధారణ|# నిర్ధారణలు|వాలెట్|బిట్‌కాయిన్|వాలెట్ లేదు|జోడించు',
  ta: 'இருப்பு|பெற்றவை|அனுப்பியவை|பணப்பைகள்|TARA பூட்டப்பட்டுள்ளது|தொகைகள் மறைக்கப்பட்டுள்ளன|ஒத்திசைவுக்குக் காத்திருக்கிறது|திறந்த பணப்பைகள் இல்லை|புதுப்பிக்க முடியவில்லை|விகிதம் நிலுவையில்|கடைசிப் பரிவர்த்தனை|# உறுதிப்படுத்தல்|# உறுதிப்படுத்தல்கள்|வாலெட்|பிட்காயின்|பணப்பை இல்லை|சேர்',
  ha: 'Ma’auni|An karɓa|An aika|Walat|An kulle TARA|An ɓoye adadi|Ana jiran daidaitawa|Babu walat a buɗe|An kasa sabuntawa|Ana jiran farashi|Mu’amala ta ƙarshe|Tabbatarwa · #|Tabbatarwa · #|Walat|Bitcoin|Babu walat|Ƙara',
  pcm: 'Balance|Received|Sent|Wallets|TARA dey locked|Amount dey hidden|Dey wait to sync|No wallet dey open|Update no work|Dey wait for rate|Last transaction|# confirmation|# confirmations|Wallet|Bitcoin|No wallet yet|Add wallet',
  sw: 'Salio|Zilizopokelewa|Zilizotumwa|Pochi|TARA imefungwa|Kiasi kimefichwa|Inasubiri usawazishaji|Hakuna pochi iliyofunguliwa|Imeshindwa kusasisha|Inasubiri bei|Muamala wa mwisho|Uthibitisho · #|Uthibitisho · #|Pochi|Bitcoin|Hakuna pochi|Ongeza',
  tl: 'Balanse|Natanggap|Naipadala|Mga wallet|Naka-lock ang TARA|Nakatago ang halaga|Naghihintay ng sync|Walang naka-unlock na wallet|Hindi makapag-update|Naghihintay ng palitan|Huling transaksyon|# kumpirmasyon|# kumpirmasyon|Wallet|Bitcoin|Wala pang wallet|Magdagdag',
};
const keys = ['balance','received','sent','wallets','locked','hidden','incomplete','noWallet',
  'error','noRate','latest','oneConfirmation','confirmations','wallet','bitcoin','empty','add'];
const labelsByLanguage = new Map(Object.entries(translations).map(([language, text]) => {
  const values = text.split('|');
  const labels = Object.fromEntries(keys.map((key, index) => [key, values[index]]));
  return [language, Object.freeze(labels)];
}));

export function widgetLabels(language) {
  return labelsByLanguage.get(language) ?? labelsByLanguage.get('en');
}
