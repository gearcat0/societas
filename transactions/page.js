
const btns=[...document.querySelectorAll('button[data-f]')];
function apply(f){
  btns.forEach(b=>b.setAttribute('aria-pressed',String(b.dataset.f===f)));
  document.querySelectorAll('section[data-stage]').forEach(s=>{
    let n=0;
    s.querySelectorAll('tbody tr[data-who]').forEach(r=>{
      const show=f==='all'||r.dataset.who===f;r.hidden=!show;if(show)n++;
      const t=r.querySelector('.tog');
      if(t)document.getElementById(t.getAttribute('aria-controls')).hidden=!(show&&t.getAttribute('aria-expanded')==='true');
    });
    s.querySelector('[data-count]').textContent=n;
    let e=s.querySelector('.empty');
    if(n===0&&!e){e=document.createElement('p');e.className='empty';e.textContent='No transactions from this account in this stage.';s.appendChild(e);}
    if(e)e.hidden=n!==0;
    s.querySelector('.scroll').hidden=n===0;
  });
}
btns.forEach(b=>b.addEventListener('click',()=>apply(b.dataset.f)));
document.querySelectorAll('.tog').forEach(t=>t.addEventListener('click',()=>{
  const open=t.getAttribute('aria-expanded')!=='true';
  t.setAttribute('aria-expanded',String(open));
  document.getElementById(t.getAttribute('aria-controls')).hidden=!open;
}));
