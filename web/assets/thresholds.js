// All values are illustrative recommendations calculated on this device.
const capacity = document.getElementById('capacity');
const emergency = document.getElementById('emergency');
const scaleEnd = document.getElementById('scale-end');
function showThresholds() {
  const gib = Number(capacity.value);
  const limit = gib <= 32 ? Math.ceil(gib / 3) : Math.round(gib / 3);
  emergency.textContent = String(limit);
  document.querySelector('.track').style.gridTemplateColumns = limit + 'fr ' + (gib - limit) + 'fr';
  scaleEnd.textContent = gib + ' GiB';
}
capacity.addEventListener('change', showThresholds);
showThresholds();
document.getElementById('capacity-control').hidden = false;
