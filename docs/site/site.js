const innerTabs = [...document.querySelectorAll('.seg[role="tab"]')];
const detailTabs = [...document.querySelectorAll('[data-detail-tab]')];
const panels = innerTabs.map(tab => document.getElementById(tab.getAttribute('aria-controls')));
const preview = document.getElementById('inside');
const gauge = preview.querySelector('.mac-gauge');
const popover = document.getElementById('mac-popover');
const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
let activeTab = 0;
let autoCycle;
let interacted = false;

function selectTab(index) {
  activeTab = index;
  for (const tabs of [innerTabs, detailTabs]) {
    tabs.forEach((tab, position) => {
      tab.setAttribute('aria-selected', String(position === index));
      tab.tabIndex = position === index ? 0 : -1;
    });
  }
  panels.forEach((panel, position) => { panel.hidden = position !== index; });
}

function setPopover(open) {
  gauge.setAttribute('aria-expanded', String(open));
  popover.hidden = !open;
}

function stopCycling() {
  window.clearInterval(autoCycle);
  delete preview.dataset.autoCycle;
}

function syncCycling() {
  stopCycling();
  if (reducedMotion.matches || interacted) return;
  preview.dataset.autoCycle = '';
  autoCycle = window.setInterval(() => selectTab((activeTab + 1) % panels.length), 6000);
}

preview.addEventListener('focusin', () => {
  interacted = true;
  stopCycling();
});
gauge.addEventListener('click', () => setPopover(popover.hidden));
popover.addEventListener('keydown', event => {
  if (event.key !== 'Escape') return;
  setPopover(false);
  gauge.focus();
});
reducedMotion.addEventListener('change', syncCycling);
syncCycling();

for (const tabs of [innerTabs, detailTabs]) {
  tabs.forEach((tab, index) => {
    tab.addEventListener('click', () => {
      interacted = true;
      stopCycling();
      setPopover(true);
      selectTab(index);
    });
    tab.addEventListener('keydown', event => {
      let next;
      if (event.key === 'ArrowRight') next = (index + 1) % tabs.length;
      else if (event.key === 'ArrowLeft') next = (index + tabs.length - 1) % tabs.length;
      else if (event.key === 'Home') next = 0;
      else if (event.key === 'End') next = tabs.length - 1;
      else return;
      event.preventDefault();
      setPopover(true);
      selectTab(next);
      tabs[next].focus();
    });
  });
}

const usageProvider = document.getElementById('usage-provider');
const modelFields = ['name', 'source', 'input', 'output', 'total'];
const modelCards = [...document.querySelectorAll('.usage-model')].map(card =>
  modelFields.map(field => card.querySelector(`[data-model-${field}]`))
);
const usage = {
  today: { provider: usageProvider.textContent, models: modelCards.map(card => card.map(field => field.textContent)) },
  week: {
    provider: 'Azure OpenAI',
    models: [
      ['gpt-5.5', 'Azure OpenAI', '2,807,622,820', '7,642,064', '2,815,264,884'],
      ['gpt-5-chat', 'Azure OpenAI', '3,429,970', '11,088', '3,441,058']
    ]
  }
};

const windows = [...document.querySelectorAll('[data-window]')];
windows.forEach(button => button.addEventListener('click', () => {
  const sample = usage[button.dataset.window];
  usageProvider.textContent = sample.provider;
  modelCards.forEach((card, index) => {
    card.forEach((field, value) => { field.textContent = sample.models[index][value]; });
  });
  windows.forEach(option => option.setAttribute('aria-pressed', String(option === button)));
}));

const copyButton = document.getElementById('copy-commands');
const copyStatus = document.getElementById('copy-status');
const commands = [...document.querySelectorAll('[data-command]')];
let copyTimer;

copyButton.addEventListener('click', async () => {
  window.clearTimeout(copyTimer);
  try {
    await navigator.clipboard.writeText(commands.map(command => command.textContent).join('\n'));
    copyButton.textContent = 'Copied';
    copyStatus.textContent = 'Terminal commands copied.';
  } catch {
    const selection = window.getSelection();
    const range = document.createRange();
    range.setStartBefore(commands[0]);
    range.setEndAfter(commands.at(-1));
    selection.removeAllRanges();
    selection.addRange(range);
    copyButton.textContent = 'Press ⌘C';
    copyStatus.textContent = 'Clipboard unavailable. Press Command-C to copy the selected commands.';
  }
  copyTimer = window.setTimeout(() => {
    copyButton.textContent = 'Copy';
    copyStatus.textContent = '';
  }, 1800);
});
