const seats = document.getElementById('seats');
const confirmSeats = document.getElementById('confirm');
const selected = new Set(['C4', 'C5']);
const sold = new Set(['A2', 'A3', 'B6', 'B7', 'C2', 'D3', 'D4', 'D7', 'E5', 'E6', 'F2']);
const price = 38;

function update() {
  const labels = [...selected].sort().join('、');
  document.getElementById('picked').textContent = labels || '请选择座位';
  document.getElementById('amount').textContent = '¥' + selected.size * price;
  document.getElementById('tip').textContent = selected.size === 4
    ? '已选 4 座，取消一座后可更换' : '每人限选 4 座';
  confirmSeats.disabled = !selected.size;
  for (const button of seats.querySelectorAll('button:not(:disabled)')) {
    button.setAttribute('aria-pressed', selected.has(button.value));
  }
  document.getElementById('booking').textContent = labels;
}

for (const row of 'ABCDEF') {
  const name = document.createElement('span');
  name.textContent = row;
  seats.append(name);
  for (let i = 1; i <= 8; i++) {
    const id = row + i;
    const button = document.createElement('button');
    button.value = id;
    button.disabled = sold.has(id);
    button.title = id + (button.disabled ? ' 已售' : '');
    button.setAttribute('aria-label', button.title);
    button.onclick = () => {
      if (selected.has(id)) selected.delete(id);
      else if (selected.size < 4) selected.add(id);
      update();
    };
    seats.append(button);
  }
}
update();

const ticket = document.getElementById('ticket');
const plan = document.getElementById('plan');
confirmSeats.onclick = () => {
  plan.hidden = true;
  ticket.hidden = false;
  document.getElementById('change').focus({preventScroll: true});
};
document.getElementById('change').onclick = () => {
  plan.hidden = false;
  ticket.hidden = true;
  confirmSeats.focus({preventScroll: true});
};
