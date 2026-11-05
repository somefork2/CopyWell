"""Retention message for CopyWell Pro (shown by the App Store when a subscriber starts to cancel), a minimal retention
offer per plan, the message image and the review submission. Engine: tools/asc/retention_core.py.
    python3 tools/asc/retention.py create offers image grace submit | status | check | reoffer"""
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
import retention_core

BUNDLE_ID, PLATFORM = "com.copywell.app", "MAC_OS"
NAME = "Pro — everything you copied stays saved"
IMAGE = Path(__file__).resolve().parents[2] / "docs/screenshots/retention.png"   # tools/store-shots/retention.py
IMAGE_NAME = "Retention message — three CopyWell screens on the dark ground"

# Minimal retention offers: about 10% off for one period, priced per territory from that territory's regular price
# (CopyWell has regional prices). Eligibility: at least one paid month (the API allows 1–24, 36, 48, 60).
# (productId, reference name, offerId, duration, mode, periods)
DISCOUNT = 0.90
OFFERS = [
    ("com.copywell.pro.monthly", "Monthly — 1 month at 10% off",  "pro.monthly.off10.1m", "ONE_MONTH", "PAY_AS_YOU_GO", 1),
    ("com.copywell.pro.annual",  "Yearly — next year at 10% off", "pro.annual.off10.1y",  "ONE_YEAR",  "PAY_UP_FRONT",  1),
]

# Header and body ≤ 144 characters; no prices or offers in the text (App Review rejects them). Keys: app languages.
TEXTS = {
    "en": ("Everything you copied stays saved", "Nothing you saved is deleted. The history palette, search, screenshots with markup and screen recording pause when Pro ends and return with you."),
    "ru": ("Всё, что вы копировали, остаётся", "Ничего из сохранённого не удаляется. Палитра истории, поиск, скриншоты с разметкой и запись экрана встанут на паузу без Pro и вернутся с вами."),
    "es": ("Todo lo que copiaste sigue guardado", "Nada de lo guardado se borra. La paleta de historial, la búsqueda, las capturas anotadas y la grabación de pantalla se pausan sin Pro y vuelven."),
    "de": ("Alles, was du kopiert hast, bleibt", "Nichts Gespeichertes wird gelöscht. Verlaufspalette, Suche, markierte Screenshots und Bildschirmaufnahme pausieren ohne Pro und kehren zurück."),
    "fr": ("Tout ce que vous avez copié reste là", "Rien de ce que vous avez gardé n'est supprimé. Palette d'historique, recherche, captures annotées et enregistrement d'écran reviennent avec Pro."),
    "pt-BR": ("Tudo o que você copiou continua salvo", "Nada do que você salvou é apagado. A paleta do histórico, a busca, as capturas com marcações e a gravação de tela pausam sem o Pro e voltam."),
    "pt-PT": ("Tudo o que copiou continua guardado", "Nada do que guardou é apagado. A paleta do histórico, a pesquisa, as capturas anotadas e a gravação do ecrã pausam sem o Pro e voltam consigo."),
    "it": ("Tutto ciò che hai copiato resta salvato", "Nulla di ciò che hai salvato viene eliminato. Palette cronologia, ricerca, screenshot annotati e registrazione schermo si fermano senza Pro."),
    "nl": ("Alles wat je kopieerde blijft bewaard", "Niets wat je bewaarde wordt gewist. Het geschiedenispalet, zoeken, gemarkeerde screenshots en schermopname pauzeren zonder Pro en komen terug."),
    "sv": ("Allt du kopierat finns kvar", "Inget du sparat raderas. Historikpaletten, sökning, skärmbilder med markeringar och skärminspelning pausas utan Pro och återvänder med dig."),
    "da": ("Alt, du har kopieret, bliver gemt", "Intet, du har gemt, slettes. Historikpaletten, søgning, skærmbilleder med markering og skærmoptagelse sættes på pause uden Pro og kommer igen."),
    "nb": ("Alt du har kopiert, blir lagret", "Ingenting du har lagret, slettes. Historikpaletten, søk, skjermbilder med markering og skjermopptak settes på pause uten Pro og kommer tilbake."),
    "fi": ("Kaikki kopioimasi säilyy", "Mitään tallentamaasi ei poisteta. Historiapaletti, haku, merkityt kuvakaappaukset ja näytön tallennus ovat tauolla ilman Pro-tilausta."),
    "pl": ("Wszystko, co skopiowałeś, zostaje", "Nic z zapisanego nie jest usuwane. Paleta historii, wyszukiwanie, zrzuty z adnotacjami i nagrywanie ekranu zatrzymają się bez Pro i wrócą."),
    "cs": ("Vše, co jste zkopírovali, zůstává", "Nic z uloženého se nemaže. Paleta historii, hledání, snímky s poznámkami a nahrávání obrazovky se bez Pro pozastaví a vrátí se s vámi."),
    "sk": ("Všetko, čo ste skopírovali, zostáva", "Nič z uloženého sa nemaže. Paleta historii, hľadanie, snímky s poznámkami a nahrávanie obrazovky sa bez Pro pozastavia a vrátia sa s vami."),
    "hu": ("Minden, amit kimásoltál, megmarad", "Semmi mentett nem törlődik. Az előzménypaletta, a keresés, a jelölt képernyőképek és a képernyőfelvétel szünetelnek Pro nélkül, és visszatérnek."),
    "ro": ("Tot ce ai copiat rămâne salvat", "Nimic din ce ai salvat nu se șterge. Paleta istoricului, căutarea, capturile cu adnotări și înregistrarea ecranului se opresc fără Pro și revin."),
    "hr": ("Sve što ste kopirali ostaje", "Ništa spremljeno se ne briše. Paleta historii, pretraga, snimke zaslona s oznakama i snimanje zaslona pauziraju bez Pro-a i vraćaju se s vama."),
    "sl": ("Vse, kar ste kopirali, ostane", "Nič shranjenega se ne izbriše. Paleta zgodovine, iskanje, posnetki zaslona z oznakami in snemanje zaslona se brez Pro ustavijo in se vrnejo."),
    "ca": ("Tot el que has copiat es queda", "Res del que has desat s'esborra. La paleta d'historial, la cerca, les captures anotades i la gravació de pantalla es pausen sense Pro i tornen."),
    "el": ("Ό,τι αντέγραψες μένει αποθηκευμένο", "Τίποτα αποθηκευμένο δεν διαγράφεται. Παλέτα ιστορικού, αναζήτηση, στιγμιότυπα με σημειώσεις και εγγραφή οθόνης παύουν χωρίς Pro και επιστρέφουν."),
    "tr": ("Kopyaladığın her şey kayıtlı kalır", "Kaydettiğin hiçbir şey silinmez. Geçmiş paleti, arama, işaretli ekran görüntüleri ve ekran kaydı Pro bitince durur; sen döner dönmez geri gelir."),
    "uk": ("Усе, що ви копіювали, лишається", "Нічого зі збереженого не видаляється. Палітра історії, пошук, знімки з розміткою і запис екрана стануть на паузу без Pro і повернуться з вами."),
    "ja": ("コピーしたものはすべて残ります", "保存したものは削除されません。履歴パレット、検索、注釈付きスクリーンショット、画面収録はPro終了時に一時停止し、戻ってきたときに再開します。"),
    "ko": ("복사한 모든 것은 그대로 남아요", "저장한 것은 삭제되지 않아요. 기록 팔레트, 검색, 마크업 스크린샷과 화면 녹화는 Pro가 끝나면 잠시 멈추고, 돌아오시면 바로 다시 열려요."),
    "zh-Hans": ("你复制过的一切都还在", "已保存的内容不会被删除。历史面板、搜索、带标注的截图和屏幕录制会在 Pro 结束时暂停，你一回来就会恢复。"),
    "zh-Hant": ("你複製過的一切都還在", "已儲存的內容不會被刪除。歷史面板、搜尋、帶標註的截圖和螢幕錄製會在 Pro 結束時暫停，你一回來就會恢復。"),
    "ar": ("كل ما نسخته يبقى محفوظًا", "لا يُحذف شيء مما حفظته. لوحة السجل والبحث ولقطات الشاشة مع التعليقات وتسجيل الشاشة تتوقف مؤقتًا عند انتهاء Pro وتعود فور عودتك."),
    "he": ("כל מה שהעתקת נשאר שמור", "שום דבר ששמרת לא נמחק. פלטת ההיסטוריה, החיפוש, צילומי מסך עם סימון והקלטת המסך מושהים כשה-Pro מסתיים וחוזרים כשתחזרו."),
    "ur": ("جو کچھ آپ نے کاپی کیا، محفوظ رہتا ہے", "محفوظ کیا ہوا کچھ بھی حذف نہیں ہوتا۔ ہسٹری پیلٹ، تلاش، نشان زدہ اسکرین شاٹس اور اسکرین ریکارڈنگ Pro ختم ہونے پر رک جاتے ہیں اور لوٹ آتے ہیں۔"),
    "id": ("Semua yang Anda salin tetap tersimpan", "Tidak ada yang tersimpan dihapus. Palet riwayat, pencarian, tangkapan layar dengan markup, dan perekaman layar berhenti tanpa Pro dan kembali."),
    "ms": ("Semua yang anda salin kekal tersimpan", "Tiada yang disimpan dipadam. Palet sejarah, carian, tangkapan skrin bertanda dan rakaman skrin terhenti apabila Pro tamat dan kembali semula."),
    "hi": ("जो भी आपने कॉपी किया, सहेजा रहता है", "सहेजा हुआ कुछ भी नहीं मिटता। हिस्ट्री पैलेट, खोज, मार्कअप वाले स्क्रीनशॉट और स्क्रीन रिकॉर्डिंग Pro खत्म होने पर रुकते हैं और लौट आते हैं।"),
    "bn": ("যা কপি করেছেন, সব সংরক্ষিত থাকে", "সংরক্ষিত কিছুই মোছা হয় না। হিস্ট্রি প্যালেট, খোঁজ, মার্কআপসহ স্ক্রিনশট ও স্ক্রিন রেকর্ডিং Pro শেষ হলে থেমে যায় এবং আপনি ফিরলেই ফিরে আসে।"),
    "mr": ("तुम्ही कॉपी केलेले सर्व जतन राहते", "जतन केलेले काहीही मिटत नाही. हिस्ट्री पॅलेट, शोध, मार्कअपसह स्क्रीनशॉट आणि स्क्रीन रेकॉर्डिंग Pro संपल्यावर थांबतात आणि तुम्ही परतताच परत येतात."),
    "gu": ("તમે કૉપિ કરેલું બધું સચવાયેલું રહે છે", "સાચવેલું કંઈ ભૂંસાતું નથી. હિસ્ટ્રી પૅલેટ, શોધ, માર્કઅપ સાથેના સ્ક્રીનશૉટ અને સ્ક્રીન રેકોર્ડિંગ Pro પૂરું થતાં થોભે છે અને પાછા આવે છે."),
    "ta": ("நீங்கள் நகலெடுத்த அனைத்தும் சேமிக்கப்பட்டிருக்கும்", "சேமித்த எதுவும் நீக்கப்படாது. வரலாற்றுத் தட்டு, தேடல், குறிப்புகளுடன் ஸ்கிரீன்ஷாட், திரைப் பதிவு Pro முடிந்ததும் நின்று, பின் மீளும்."),
    "te": ("మీరు కాపీ చేసినవన్నీ భద్రంగా ఉంటాయి", "భద్రపరచినది ఏదీ తొలగించబడదు. హిస్టరీ ప్యాలెట్, శోధన, మార్కప్ స్క్రీన్‌షాట్‌లు, స్క్రీన్ రికార్డింగ్ Pro ముగిసినప్పుడు ఆగి, తిరిగి వస్తాయి."),
    "kn": ("ನೀವು ನಕಲಿಸಿದ್ದೆಲ್ಲ ಉಳಿದಿರುತ್ತದೆ", "ಉಳಿಸಿದ ಯಾವುದೂ ಅಳಿಸಲಾಗುವುದಿಲ್ಲ. ಇತಿಹಾಸ ಪ್ಯಾಲೆಟ್, ಹುಡುಕಾಟ, ಗುರುತು ಹಾಕಿದ ಸ್ಕ್ರೀನ್‌ಶಾಟ್ ಮತ್ತು ಪರದೆ ರೆಕಾರ್ಡಿಂಗ್ Pro ಮುಗಿದಾಗ ನಿಲ್ಲುತ್ತವೆ, ಮರಳುತ್ತವೆ."),
    "ml": ("നിങ്ങൾ പകർത്തിയതെല്ലാം സൂക്ഷിച്ചിരിക്കും", "സൂക്ഷിച്ചതൊന്നും മായ്ക്കില്ല. ഹിസ്റ്ററി പാലറ്റ്, തിരയൽ, അടയാളപ്പെടുത്തിയ സ്ക്രീൻഷോട്ടുകൾ, സ്ക്രീൻ റെക്കോർഡിംഗ് Pro തീരുമ്പോൾ നിൽക്കും."),
    "pa": ("ਜੋ ਵੀ ਤੁਸੀਂ ਕਾਪੀ ਕੀਤਾ, ਸਾਂਭਿਆ ਰਹਿੰਦਾ ਹੈ", "ਸਾਂਭਿਆ ਹੋਇਆ ਕੁਝ ਵੀ ਨਹੀਂ ਮਿਟਦਾ। ਹਿਸਟਰੀ ਪੈਲੇਟ, ਖੋਜ, ਮਾਰਕਅੱਪ ਵਾਲੇ ਸਕ੍ਰੀਨਸ਼ਾਟ ਅਤੇ ਸਕ੍ਰੀਨ ਰਿਕਾਰਡਿੰਗ Pro ਖ਼ਤਮ ਹੋਣ 'ਤੇ ਰੁਕਦੇ ਹਨ ਅਤੇ ਵਾਪਸ ਆਉਂਦੇ ਹਨ।"),
    "or": ("ଆପଣ କପି କରିଥିବା ସବୁ ସଞ୍ଚିତ ରହେ", "ସଞ୍ଚିତ କିଛି ବି ଲିଭେ ନାହିଁ। ହିଷ୍ଟ୍ରି ପ୍ୟାଲେଟ୍, ଖୋଜ, ମାର୍କଅପ୍ ସହ ସ୍କ୍ରିନସଟ୍ ଓ ସ୍କ୍ରିନ ରେକର୍ଡିଂ Pro ଶେଷ ହେଲେ ଅଟକେ ଏବଂ ଆପଣ ଫେରିଲେ ଫେରିଆସେ।"),
    "th": ("ทุกอย่างที่คุณคัดลอกยังถูกเก็บไว้", "ไม่มีอะไรที่บันทึกไว้ถูกลบ พาเลตประวัติ การค้นหา ภาพหน้าจอพร้อมมาร์กอัป และการบันทึกหน้าจอ จะหยุดชั่วคราวเมื่อ Pro สิ้นสุด และกลับมาพร้อมคุณ"),
    "vi": ("Mọi thứ bạn đã sao chép vẫn được lưu", "Không gì bạn đã lưu bị xóa. Bảng lịch sử, tìm kiếm, ảnh chụp màn hình có chú thích và ghi màn hình tạm dừng khi Pro kết thúc và trở lại với bạn."),
}

if __name__ == "__main__":
    retention_core.main(sys.modules[__name__])
