// SVG helpers for how-it-works.html figures. Put DEFS first inside <svg class="dg" viewBox=…>.
//   box(x, y, w, h, title, sub?, highlight?)   arrow(pathD, highlight?, dashed?)   lbl(x, y, text, highlight?, anchor?)
window.DEFS = `<defs>
  <marker id="ar" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path class="mk" d="M0 0 10 5 0 10z"/></marker>
  <marker id="arh" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path class="mk hl" d="M0 0 10 5 0 10z"/></marker></defs>`;
window.box = (x, y, w, h, t, s, hl) => `<rect class="n${hl ? " hl" : ""}" x="${x}" y="${y}" width="${w}" height="${h}" rx="8"/>
  <text class="t" x="${x + w / 2}" y="${y + (s ? h / 2 - 3 : h / 2 + 4)}" text-anchor="middle">${t}</text>${s ? `<text class="s" x="${x + w / 2}" y="${y + h / 2 + 13}" text-anchor="middle">${s}</text>` : ""}`;
window.arrow = (d, hl, dash) => `<path class="ln${hl ? " hl" : ""}${dash ? " dash" : ""}" d="${d}" marker-end="url(#${hl ? "arh" : "ar"})"/>`;
window.lbl = (x, y, t, hl, a = "middle") => `<text class="l${hl ? " hl" : ""}" x="${x}" y="${y}" text-anchor="${a}">${t}</text>`;
