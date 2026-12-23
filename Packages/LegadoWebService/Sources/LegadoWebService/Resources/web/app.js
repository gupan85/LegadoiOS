(function () {
  "use strict";

  var TOKEN_KEY = "legado.web.token";
  var state = {
    token: sessionStorage.getItem(TOKEN_KEY) || "",
    sources: [],
    checkStates: {},
    checkSession: null,
    checkTimer: null,
    currentBook: null,
    chapters: [],
    currentRuleId: null
  };

  function $(id) { return document.getElementById(id); }
  function esc(value) {
    return String(value == null ? "" : value)
      .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;").replace(/'/g, "&#39;");
  }
  function setConn(text, ok) {
    var el = $("connState");
    el.textContent = text;
    el.style.color = ok === true ? "var(--ok)" : ok === false ? "var(--danger)" : "";
  }
  function empty(text) { return '<div class="empty">' + esc(text) + "</div>"; }

  function api(path, options) {
    options = options || {};
    var headers = Object.assign({}, options.headers || {});
    if (state.token) headers["X-Legado-Token"] = state.token;
    return fetch(path, Object.assign({}, options, { headers: headers })).then(function (res) {
      return res.json().catch(function () { return { isSuccess: false, errorMsg: "HTTP " + res.status }; });
    }).then(function (payload) {
      if (res401(payload)) { setConn("需要访问令牌", false); throw new Error(payload.errorMsg || "访问令牌无效或缺失"); }
      if (!payload || payload.isSuccess !== true) throw new Error((payload && payload.errorMsg) || "请求失败");
      setConn("已连接", true);
      return payload.data;
    });
  }
  function res401(payload) { return payload && payload.isSuccess === false && /令牌/.test(payload.errorMsg || ""); }
  function postJSON(path, body) {
    return api(path, { method: "POST", headers: { "Content-Type": "application/json; charset=utf-8" }, body: JSON.stringify(body) });
  }

  // ---------- Tabs ----------
  var loaders = {
    shelf: loadShelf, upload: function () {}, sources: loadSources, check: loadCheck,
    replace: loadRules, logs: loadLogs, rss: loadRss, help: loadHelp
  };
  Array.prototype.forEach.call(document.querySelectorAll("#tabs button"), function (btn) {
    btn.addEventListener("click", function () {
      Array.prototype.forEach.call(document.querySelectorAll("#tabs button"), function (b) { b.classList.remove("active"); });
      Array.prototype.forEach.call(document.querySelectorAll(".panel"), function (p) { p.classList.remove("active"); });
      btn.classList.add("active");
      $("panel-" + btn.dataset.tab).classList.add("active");
      var loader = loaders[btn.dataset.tab];
      if (loader) { try { loader(); } catch (e) { console.error(e); } }
    });
  });

  // ---------- Token ----------
  $("tokenForm").addEventListener("submit", function (event) {
    event.preventDefault();
    state.token = $("tokenInput").value.trim();
    if (!state.token) { setConn("请输入访问令牌", false); return; }
    sessionStorage.setItem(TOKEN_KEY, state.token);
    $("logoutBtn").hidden = false;
    loadShelf().catch(showError);
  });
  $("logoutBtn").addEventListener("click", function () {
    state.token = "";
    sessionStorage.removeItem(TOKEN_KEY);
    $("tokenInput").value = "";
    $("logoutBtn").hidden = true;
    setConn("未连接");
  });
  function showError(error) {
    setConn(error && error.message ? error.message : "请求失败", false);
    console.error(error);
  }

  // ---------- Shelf ----------
  function loadShelf() {
    return api("/getBookshelf").then(function (books) {
      $("shelfHint").textContent = "共 " + books.length + " 本";
      if (!books.length) { $("shelfList").innerHTML = empty("书架还是空的：到「WiFi 传书」上传一本，或在 App 内添加书籍"); return; }
      $("shelfList").innerHTML = books.map(function (book) {
        var progress = book.durChapterTitle ? "读到：" + esc(book.durChapterTitle) : "未开始阅读";
        return '<div class="card clickable" data-book="' + esc(book.bookUrl) + '"><div>' +
          '<div class="title">' + esc(book.name) + '</div>' +
          '<div class="meta">' + esc(book.author || "佚名") + " · " + esc(book.originName || book.origin || "本地") + "</div>" +
          '<div class="meta">' + progress + "</div></div>" +
          '<span class="badge">' + esc(book.isLocal ? "本地" : "在线") + "</span></div>";
      }).join("");
      Array.prototype.forEach.call($("shelfList").querySelectorAll(".card"), function (card) {
        card.addEventListener("click", function () {
          var book = books.find(function (b) { return b.bookUrl === card.dataset.book; });
          if (book) openBook(book);
        });
      });
    });
  }
  function openBook(book) {
    state.currentBook = book;
    $("reader").hidden = false;
    $("readerTitle").textContent = book.name;
    $("content").textContent = "";
    $("toc").innerHTML = empty("正在加载目录…");
    api("/getChapterList?url=" + encodeURIComponent(book.bookUrl)).then(function (chapters) {
      state.chapters = chapters;
      if (!chapters.length) { $("toc").innerHTML = empty("目录为空"); return; }
      $("toc").innerHTML = chapters.map(function (chapter) {
        return '<button data-index="' + chapter.index + '">' + esc(chapter.index + 1) + ". " + esc(chapter.title) + "</button>";
      }).join("");
      Array.prototype.forEach.call($("toc").querySelectorAll("button"), function (btn) {
        btn.addEventListener("click", function () { loadChapter(Number(btn.dataset.index), btn); });
      });
      loadChapter(chapters[0].index, $("toc").querySelector("button"));
    }).catch(function (error) {
      $("toc").innerHTML = empty("加载目录失败：" + error.message);
    });
  }
  function loadChapter(index, button) {
    if (!state.currentBook) return;
    Array.prototype.forEach.call($("toc").querySelectorAll("button"), function (b) { b.classList.remove("active"); });
    if (button) button.classList.add("active");
    $("content").textContent = "正在加载正文…";
    api("/getBookContent?url=" + encodeURIComponent(state.currentBook.bookUrl) + "&index=" + index)
      .then(function (text) { $("content").textContent = text || "（空）"; })
      .catch(function (error) { $("content").textContent = "加载正文失败：" + error.message; });
  }
  $("refreshShelf").addEventListener("click", function () { loadShelf().catch(showError); });
  $("backToShelf").addEventListener("click", function () { $("reader").hidden = true; });

  // ---------- Upload ----------
  function uploadFiles(files) {
    if (!files || !files.length) return;
    var form = new FormData();
    Array.prototype.forEach.call(files, function (file) { form.append("files", file, file.name); });
    $("uploadList").insertAdjacentHTML("afterbegin", '<div class="card"><div class="title">正在上传 ' + files.length + " 个文件…</div></div>");
    api("/upload", { method: "POST", body: form }).then(function (results) {
      $("uploadList").innerHTML = results.map(function (item) {
        return '<div class="card"><div><div class="title">' + esc(item.fileName) + "</div>" +
          '<div class="meta">' + (item.imported ? "已导入书架" : "已保存到导入目录，请在 App 书架确认导入") + "</div></div>" +
          '<span class="badge ' + (item.imported ? "ok" : "warn") + '">' + (item.imported ? "已导入" : "已保存") + "</span></div>";
      }).join("") + $("uploadList").innerHTML.replace(/<div class="card"><div class="title">正在上传[^]*?<\/div><\/div>/, "");
      loadShelf().catch(function () {});
    }).catch(function (error) {
      $("uploadList").insertAdjacentHTML("afterbegin", '<div class="card"><div class="title" style="color:var(--danger)">上传失败：' + esc(error.message) + "</div></div>");
    });
  }
  $("fileInput").addEventListener("change", function (event) { uploadFiles(event.target.files); event.target.value = ""; });
  var dropzone = $("dropzone");
  ["dragenter", "dragover"].forEach(function (name) {
    dropzone.addEventListener(name, function (event) { event.preventDefault(); dropzone.classList.add("drag"); });
  });
  ["dragleave", "drop"].forEach(function (name) {
    dropzone.addEventListener(name, function (event) { event.preventDefault(); dropzone.classList.remove("drag"); });
  });
  dropzone.addEventListener("drop", function (event) { uploadFiles(event.dataTransfer.files); });

  // ---------- Sources ----------
  function loadSources() {
    return api("/getBookSources").then(function (sources) {
      state.sources = sources;
      renderSources();
      return sources;
    });
  }
  function renderSources() {
    var keyword = ($("sourceSearch").value || "").trim().toLowerCase();
    var list = state.sources.filter(function (source) {
      if (!keyword) return true;
      return (source.bookSourceName || "").toLowerCase().indexOf(keyword) >= 0 || (source.bookSourceUrl || "").toLowerCase().indexOf(keyword) >= 0;
    });
    if (!list.length) { $("sourceList").innerHTML = empty("没有匹配的书源"); return; }
    $("sourceList").innerHTML = list.map(function (source) {
      return '<div class="card clickable" data-url="' + esc(source.bookSourceUrl) + '"><div>' +
        '<div class="title">' + esc(source.bookSourceName) + (source.isJsSource ? '<span class="badge">JS</span>' : "") + "</div>" +
        '<div class="meta">' + esc(source.bookSourceUrl) + "</div>" +
        '<div class="meta">' + esc(source.bookSourceGroup || "未分组") + " · " + (source.enabled ? "已启用" : "已禁用") + "</div></div>" +
        '<button class="ghost">编辑</button></div>';
    }).join("");
    Array.prototype.forEach.call($("sourceList").querySelectorAll(".card"), function (card) {
      card.addEventListener("click", function () { editSource(card.dataset.url); });
    });
  }
  function editSource(url) {
    var source = state.sources.find(function (s) { return s.bookSourceUrl === url; });
    if (!source) return;
    $("sourceEditor").hidden = false;
    $("sourceEditorTitle").textContent = "编辑书源：" + source.bookSourceName;
    $("sourceAsJS").checked = false;
    $("sourceAsJS").disabled = true;
    $("sourceText").value = JSON.stringify(source, null, 2);
    $("sourceText").dataset.url = url;
    $("sourceMsg").textContent = "";
  }
  function newSource() {
    $("sourceEditor").hidden = false;
    $("sourceEditorTitle").textContent = "新建书源";
    $("sourceAsJS").disabled = false;
    $("sourceAsJS").checked = false;
    $("sourceText").value = JSON.stringify({
      bookSourceName: "", bookSourceUrl: "https://", bookSourceGroup: "Web", enabled: true, bookSourceType: 0,
      searchUrl: "", ruleSearch: { bookList: "", name: "", author: "", bookUrl: "" },
      ruleBookInfo: {}, ruleToc: { chapterList: "", chapterName: "", chapterUrl: "" }, ruleContent: { content: "" }
    }, null, 2);
    $("sourceText").dataset.url = "";
    $("sourceMsg").textContent = "";
  }
  $("refreshSources").addEventListener("click", function () { loadSources().catch(showError); });
  $("sourceSearch").addEventListener("input", renderSources);
  $("newSource").addEventListener("click", newSource);
  $("closeSource").addEventListener("click", function () { $("sourceEditor").hidden = true; });
  $("saveSource").addEventListener("click", function () {
    var text = $("sourceText").value;
    $("sourceMsg").textContent = "正在保存…";
    var request;
    if ($("sourceAsJS").checked) {
      request = api("/saveJsSource", { method: "POST", headers: { "Content-Type": "text/plain; charset=utf-8" }, body: text });
    } else {
      var parsed;
      try { parsed = JSON.parse(text); } catch (error) { $("sourceMsg").textContent = "JSON 格式错误：" + error.message; return; }
      request = postJSON("/saveBookSource", parsed);
    }
    request.then(function () { $("sourceMsg").textContent = "已保存"; return loadSources(); }).catch(function (error) { $("sourceMsg").textContent = "保存失败：" + error.message; });
  });
  $("deleteSource").addEventListener("click", function () {
    var url = $("sourceText").dataset.url;
    if (!url) { $("sourceMsg").textContent = "新书源尚未保存"; return; }
    if (!confirm("确认删除该书源？")) return;
    postJSON("/deleteBookSources", [url]).then(function () {
      $("sourceEditor").hidden = true;
      return loadSources();
    }).catch(function (error) { $("sourceMsg").textContent = "删除失败：" + error.message; });
  });

  // ---------- Source check ----------
  function loadCheck() {
    return api("/getBookSourcesForManagement").then(function (data) {
      state.sources = data.sources || [];
      state.checkStates = {};
      (data.states || []).forEach(function (item) { state.checkStates[item.bookSourceUrl] = item; });
      renderCheck();
    });
  }
  function renderCheck() {
    if (!state.sources.length) { $("checkList").innerHTML = empty("还没有书源"); return; }
    $("checkList").innerHTML = state.sources.map(function (source) {
      var result = state.checkStates[source.bookSourceUrl];
      var status = result ? result.status : "not_completed";
      var label = result ? result.statusLabel || result.status : "未校验";
      var detail = result && result.detail ? result.detail : "";
      return '<div class="card"><div><div class="title">' + esc(source.bookSourceName) + "</div>" +
        '<div class="meta">' + esc(source.bookSourceUrl) + "</div>" +
        (detail ? '<div class="meta">' + esc(detail) + "</div>" : "") + "</div>" +
        '<span class="badge ' + (status === "passed" ? "ok" : status === "failed" ? "fail" : "warn") + '">' + esc(label) + "</span></div>";
    }).join("");
  }
  $("startCheck").addEventListener("click", function () {
    if (!state.sources.length) { $("checkHint").textContent = "没有可校验的书源"; return; }
    $("checkHint").textContent = "正在校验…";
    postJSON("/startBookSourceCheck", { sources: state.sources }).then(function (data) {
      state.checkSession = data.sessionToken;
      $("checkHint").textContent = "校验进行中…";
      if (state.checkTimer) clearInterval(state.checkTimer);
      state.checkTimer = setInterval(pollCheck, 1000);
    }).catch(function (error) { $("checkHint").textContent = "启动失败：" + error.message; });
  });
  function pollCheck() {
    api("/getBookSourcesForManagement").then(function (data) {
      state.checkStates = {};
      (data.states || []).forEach(function (item) { state.checkStates[item.bookSourceUrl] = item; });
      renderCheck();
    }).catch(function () {});
    api("/getBookSourceCheckStates").then(function (data) {
      if (!data.sessionToken) {
        clearInterval(state.checkTimer);
        state.checkTimer = null;
        state.checkSession = null;
        $("checkHint").textContent = "校验完成";
      }
    }).catch(function () {});
  }
  $("stopCheck").addEventListener("click", function () {
    if (!state.checkSession) { $("checkHint").textContent = "当前没有进行中的校验"; return; }
    postJSON("/stopBookSourceCheck", { sessionToken: state.checkSession }).then(function () {
      $("checkHint").textContent = "已停止";
    }).catch(function (error) { $("checkHint").textContent = "停止失败：" + error.message; });
  });

  // ---------- Replace rules ----------
  function loadRules() {
    return api("/getReplaceRules").then(function (rules) {
      if (!rules.length) { $("ruleList").innerHTML = empty("还没有替换规则"); return; }
      $("ruleList").innerHTML = rules.map(function (rule) {
        return '<div class="card clickable" data-id="' + rule.id + '"><div>' +
          '<div class="title">' + esc(rule.name || "未命名") + (rule.isEnabled ? "" : '<span class="badge warn">已禁用</span>') + "</div>" +
          '<div class="meta">' + esc(rule.pattern) + " → " + esc(rule.replacement) + "</div></div>" +
          '<span class="badge">' + (rule.isRegex ? "正则" : "文本") + "</span></div>";
      }).join("");
      Array.prototype.forEach.call($("ruleList").querySelectorAll(".card"), function (card) {
        card.addEventListener("click", function () {
          var rule = rules.find(function (r) { return String(r.id) === card.dataset.id; });
          if (rule) editRule(rule);
        });
      });
    });
  }
  function editRule(rule) {
    $("ruleEditor").hidden = false;
    state.currentRuleId = rule ? rule.id : null;
    $("ruleName").value = rule ? rule.name : "";
    $("ruleGroup").value = rule ? (rule.group || "") : "";
    $("rulePattern").value = rule ? rule.pattern : "";
    $("ruleReplacement").value = rule ? rule.replacement : "";
    $("ruleRegex").checked = rule ? !!rule.isRegex : true;
    $("ruleEnabled").checked = rule ? !!rule.isEnabled : true;
    $("ruleSample").value = "";
    $("ruleTestResult").hidden = true;
    $("ruleMsg").textContent = "";
  }
  function currentRule() {
    return {
      id: state.currentRuleId || 0, name: $("ruleName").value.trim(), pattern: $("rulePattern").value,
      replacement: $("ruleReplacement").value, isRegex: $("ruleRegex").checked, isEnabled: $("ruleEnabled").checked,
      group: $("ruleGroup").value.trim() || null, scopeTitle: true, scopeContent: true
    };
  }
  $("refreshRules").addEventListener("click", function () { loadRules().catch(showError); });
  $("newRule").addEventListener("click", function () { editRule(null); });
  $("closeRule").addEventListener("click", function () { $("ruleEditor").hidden = true; });
  $("saveRule").addEventListener("click", function () {
    postJSON("/saveReplaceRule", currentRule()).then(function (saved) {
      if (saved && saved.length) state.currentRuleId = saved[0].id;
      $("ruleMsg").textContent = "已保存";
      return loadRules();
    }).catch(function (error) { $("ruleMsg").textContent = "保存失败：" + error.message; });
  });
  $("testRule").addEventListener("click", function () {
    postJSON("/testReplaceRule", { rule: currentRule(), text: $("ruleSample").value }).then(function (result) {
      $("ruleTestResult").hidden = false;
      $("ruleTestResult").textContent = result;
    }).catch(function (error) {
      $("ruleTestResult").hidden = false;
      $("ruleTestResult").textContent = "测试失败：" + error.message;
    });
  });

  // ---------- HTTP logs ----------
  function loadLogs() {
    return api("/getHttpLogs?limit=50").then(function (data) {
      $("logsHint").textContent = (data.recording ? "记录中" : "未开启记录") + " · 最近 " + data.logs.length + " 条";
      if (!data.logs.length) { $("logList").innerHTML = empty("暂无 HTTP 日志（可在 App 的 HTTP 日志页开启记录）"); return; }
      $("logList").innerHTML = data.logs.map(function (log) {
        return '<div class="card clickable" data-id="' + log.id + '"><div>' +
          '<div class="title">#' + log.id + " " + esc(log.method) + " " + esc(log.statusCode) + " · " + log.duration + "ms</div>" +
          '<div class="meta">' + esc(log.url) + "</div></div></div>";
      }).join("");
      Array.prototype.forEach.call($("logList").querySelectorAll(".card"), function (card) {
        card.addEventListener("click", function () {
          api("/getHttpLog?id=" + card.dataset.id).then(function (detail) {
            $("logDetail").hidden = false;
            $("logDetail").textContent = detail.text;
          }).catch(function (error) { $("logDetail").hidden = false; $("logDetail").textContent = error.message; });
        });
      });
    });
  }
  $("refreshLogs").addEventListener("click", function () { loadLogs().catch(showError); });

  // ---------- RSS ----------
  function loadRss() {
    return api("/getRssSources").then(function (sources) {
      $("rssHint").textContent = "共 " + sources.length + " 个订阅源";
      if (!sources.length) { $("rssList").innerHTML = empty("还没有订阅源"); return; }
      $("rssList").innerHTML = sources.map(function (source) {
        return '<div class="card"><div><div class="title">' + esc(source.sourceName) + "</div>" +
          '<div class="meta">' + esc(source.sourceUrl) + "</div></div>" +
          '<span class="badge ' + (source.enabled ? "ok" : "warn") + '">' + (source.enabled ? "已启用" : "已禁用") + "</span></div>";
      }).join("");
    });
  }
  $("refreshRss").addEventListener("click", function () { loadRss().catch(showError); });
  $("loadArticles").addEventListener("click", function () {
    api("/getRssArticles").then(function (articles) {
      if (!articles.length) { $("rssArticles").innerHTML = empty("暂无文章"); return; }
      $("rssArticles").innerHTML = articles.map(function (article) {
        var title = article.title || article.name || "（无标题）";
        var link = article.link || article.url || "";
        return '<div class="card"><div><div class="title">' + esc(title) + "</div>" +
          '<div class="meta">' + esc(article.pubDate || article.origin || "") + "</div>" +
          (link ? '<div class="meta">' + esc(link) + "</div>" : "") + "</div></div>";
      }).join("");
    }).catch(function (error) { $("rssArticles").innerHTML = empty("加载失败：" + error.message); });
  });

  // ---------- Help ----------
  function loadHelp() {
    return api("/getHelpDocs").then(function (docs) {
      $("helpList").innerHTML = docs.map(function (doc) {
        return '<div class="card clickable" data-name="' + esc(doc.name) + '"><div>' +
          '<div class="title">' + esc(doc.title) + "</div>" +
          '<div class="meta">' + esc(doc.summary) + "</div></div>" +
          '<span class="badge">' + esc(doc.name) + "</span></div>";
      }).join("");
      Array.prototype.forEach.call($("helpList").querySelectorAll(".card"), function (card) {
        card.addEventListener("click", function () {
          api("/getHelpDoc?name=" + encodeURIComponent(card.dataset.name)).then(function (doc) {
            $("helpContent").hidden = false;
            $("helpContent").textContent = doc.markdown;
          }).catch(function (error) { $("helpContent").hidden = false; $("helpContent").textContent = error.message; });
        });
      });
    });
  }

  // ---------- Boot ----------
  if (state.token) {
    $("tokenInput").value = state.token;
    $("logoutBtn").hidden = false;
    loadShelf().catch(function () {});
  } else {
    api("/getJsSourceApiTokenRequired").then(function (required) {
      if (required) setConn("请输入访问令牌后连接"); else { setConn("已连接（未启用令牌保护）", true); loadShelf().catch(function () {}); }
    }).catch(function () { setConn("等待连接"); });
  }
})();
