// ?lang=ar: Arabic strings from data-ar, whole page right to left
if (AR) {
  const root = document.documentElement;
  root.lang = 'ar'; root.dir = 'rtl';
  document.title = 'فرقان · من الصوت إلى الكلمة';
  document.querySelectorAll('[data-ar]').forEach(n => n.textContent = n.dataset.ar);
  document.querySelectorAll('[data-ar-label]').forEach(n => n.setAttribute('aria-label', n.dataset.arLabel));
  const link = document.querySelector('#language');
  link.textContent = 'English'; link.href = '?'; link.lang = 'en';
  document.querySelectorAll('.brand img, .foot-logo').forEach(i => i.src = 'assets/brand/furqan-lockup-bilingual-on-dark.svg');
}
