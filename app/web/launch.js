// The Umbrel gateway selects the connection before serving this page.
(() => {
  const panel = document.getElementById('startup');
  const message = document.getElementById('startup-message');
  const retry = document.getElementById('startup-retry');
  // The shared display language is available only after the vault opens.
  const loadingText = {
    de: ["Wallet wird geöffnet …", "TARA konnte die Oberfläche noch nicht laden. Prüfe, ob das Umbrel-Update abgeschlossen ist.", "Erneut laden"],
    en: ["Opening wallet…", "TARA could not load the app. Check that the Umbrel update has finished.", "Reload"],
    es: ["Abriendo la cartera…", "No se pudo cargar TARA. Comprueba que la actualización de Umbrel haya terminado.", "Volver a cargar"],
    fr: ["Ouverture du portefeuille…", "TARA n’a pas pu se charger. Vérifiez que la mise à jour d’Umbrel est terminée.", "Recharger"],
    pt: ["Abrindo a carteira…", "Não foi possível carregar o TARA. Verifique se a atualização do Umbrel terminou.", "Recarregar"],
    ru: ["Открываем кошелёк…", "Не удалось загрузить TARA. Проверьте, завершилось ли обновление Umbrel.", "Загрузить снова"],
    zh: ["正在打开钱包…", "无法加载 TARA。请检查 Umbrel 是否已完成更新。", "重新加载"],
    yue: ["開緊錢包…", "載入唔到 TARA。請檢查 Umbrel 係咪已經更新完。", "重新載入"],
    ja: ["ウォレットを開いています…", "TARA を読み込めませんでした。Umbrel の更新が完了しているか確認してください。", "再読み込み"],
    id: ["Membuka dompet…", "TARA tidak dapat dimuat. Pastikan pembaruan Umbrel sudah selesai.", "Muat ulang"],
    vi: ["Đang mở ví…", "Không tải được TARA. Hãy kiểm tra xem Umbrel đã cập nhật xong chưa.", "Tải lại"],
    tr: ["Cüzdan açılıyor…", "TARA yüklenemedi. Umbrel güncellemesinin tamamlandığını kontrol edin.", "Yeniden yükle"],
    ar: ["جارٍ فتح المحفظة…", "تعذّر تحميل TARA. تحقّق من اكتمال تحديث Umbrel.", "إعادة التحميل"],
    arz: ["المحفظة بتفتح…", "TARA ماتحمّلش. اتأكد إن تحديث Umbrel خلص.", "حمّل تاني"],
    hi: ["वॉलेट खुल रहा है…", "TARA लोड नहीं हो सका। जाँचें कि Umbrel का अपडेट पूरा हुआ है।", "फिर लोड करें"],
    mr: ["वॉलेट उघडत आहे…", "TARA लोड झाले नाही. Umbrel चे अद्यतन पूर्ण झाले आहे का ते तपासा.", "पुन्हा लोड करा"],
    bn: ["ওয়ালেট খোলা হচ্ছে…", "TARA লোড করা যায়নি। Umbrel-এর আপডেট শেষ হয়েছে কি না দেখুন।", "আবার লোড করুন"],
    ur: ["والٹ کھل رہا ہے…", "TARA لوڈ نہیں ہو سکا۔ چیک کریں کہ Umbrel کی اپ ڈیٹ مکمل ہو گئی ہے۔", "دوبارہ لوڈ کریں"],
    pnb: ["والٹ کھل رہیا اے…", "TARA لوڈ نئیں ہو سکیا۔ ویکھو Umbrel دی اپ ڈیٹ پوری ہو گئی اے۔", "مُڑ لوڈ کرو"],
    te: ["వాలెట్ తెరుచుకుంటోంది…", "TARA లోడ్ కాలేదు. Umbrel నవీకరణ పూర్తయిందో చూడండి.", "మళ్లీ లోడ్ చేయండి"],
    ta: ["பணப்பை திறக்கப்படுகிறது…", "TARA ஏற்றப்படவில்லை. Umbrel புதுப்பிப்பு முடிந்ததா எனச் சரிபார்க்கவும்.", "மீண்டும் ஏற்று"],
    ha: ["Ana buɗe walat…", "TARA bai iya loda manhajar ba. Duba ko sabuntawar Umbrel ta ƙare.", "Sake lodawa"],
    pcm: ["Wallet dey open…", "TARA no fit load. Check whether the Umbrel update don finish.", "Load am again"],
    sw: ["Inafungua pochi…", "TARA imeshindwa kupakia programu. Hakikisha sasisho la Umbrel limekamilika.", "Pakia tena"],
    tl: ["Binubuksan ang wallet…", "Hindi ma-load ang TARA. Tingnan kung tapos na ang pag-update ng Umbrel.", "I-load muli"],
  };
  const preferences = window.navigator.languages?.length
    ? window.navigator.languages : [window.navigator.language || 'en'];
  const languages = preferences.map(tag => tag.toLowerCase().split('-')[0])
    .map(code => ({fil: 'tl', lah: 'pnb'})[code] ?? code);
  const language = languages.find(code => Object.hasOwn(loadingText, code)) || 'en';
  document.documentElement.lang = language;
  document.documentElement.dir = ['ar', 'arz', 'ur', 'pnb'].includes(language) ? 'rtl' : 'ltr';
  const [opening, error, reload] = loadingText[language];
  message.textContent = opening;
  retry.textContent = reload;
  const showRetry = () => {
    message.className = '';
    message.textContent = error;
    retry.hidden = false;
  };
  retry.onclick = () => window.location.reload();
  const timer = window.setTimeout(showRetry, 30000);
  window.addEventListener('flutter-first-frame', () => {
    window.clearTimeout(timer);
    panel.remove();
  }, {once: true});
  const bootstrap = document.createElement('script');
  bootstrap.onerror = showRetry;
  bootstrap.src = 'flutter_bootstrap.js';
  document.head.appendChild(bootstrap);
})();
