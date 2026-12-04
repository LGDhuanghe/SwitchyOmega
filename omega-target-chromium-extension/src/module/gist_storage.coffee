OmegaTarget = require('omega-target')
Promise = OmegaTarget.Promise
Storage = OmegaTarget.Storage

class GistStorage extends Storage
  filename: 'SwitchyOmega.json'

  constructor: (@state, local) ->
    @_watchers = []
    @_items = {}
    @_queue = Promise.join(
      @state.get({gistId: '', gistToken: ''}), local.get(null),
      (config, options) =>
        @_gistId = config.gistId
        @_gistToken = config.gistToken
        @_items = options
    )

  _enqueue: (operation) ->
    result = @_queue.then(operation)
    @_queue = result.catch(-> null)
    result.catch (error) =>
      @state.set({lastGistError: error.message}).then -> throw error

  configure: (config) ->
    @_enqueue =>
      gistUrl = ///
        ^https://gist\.github\.com/
        (?:[^/?\#]+/)?([a-f0-9]+)/?(?:[?\#].*)?$
      ///i
      gistId = (config.gistId || '').trim().replace(gistUrl, '$1')
      gistToken = (config.gistToken || '').trim()
      unless /^[a-f0-9]+$/i.test(gistId) and gistToken
        throw new Error('请填写有效的 Gist ID 或链接，以及具有 Gist 权限的 Token。')
      @_gistId = gistId
      @_gistToken = gistToken
      @_items = {}
      return {gistId, gistToken}

  _request: (url, method = 'GET', data, raw = false) ->
    new Promise (resolve, reject) =>
      request = new XMLHttpRequest()
      request.open(method, url, true)
      request.timeout = 20000
      request.setRequestHeader('Authorization', 'Bearer ' + @_gistToken)
      unless raw
        request.setRequestHeader('Accept', 'application/vnd.github+json')
        request.setRequestHeader('X-GitHub-Api-Version', '2022-11-28')
        request.setRequestHeader('Cache-Control', 'no-cache')
      if data?
        request.setRequestHeader('Content-Type', 'application/json')
      request.onerror = -> reject(new Error('无法连接 GitHub，请检查网络或代理。'))
      request.ontimeout = -> reject(new Error('连接 GitHub 超时，请稍后重试。'))
      request.onload = ->
        unless request.status >= 200 and request.status < 300
          message = switch request.status
            when 401 then 'GitHub Token 无效或已过期。'
            when 403 then 'GitHub 拒绝访问，请检查 Token 权限或请求限额。'
            when 404 then '找不到 Gist，请检查 Gist ID 和 Token 权限。'
            when 429 then 'GitHub 请求过于频繁，请稍后重试。'
            else 'GitHub 请求失败，状态码：' + request.status
          reject(new Error(message))
          return
        try
          resolve(if raw then request.responseText else
            JSON.parse(request.responseText))
        catch error
          reject(new Error('GitHub 返回的数据不是有效的 JSON。'))
      request.send(if data? then JSON.stringify(data) else null)

  _url: -> 'https://api.github.com/gists/' + @_gistId

  _read: (allowMissing = false) ->
    unless @_gistId and @_gistToken
      return Promise.reject(new Error('请先配置 Gist ID 和 Token。'))
    @_request(@_url()).then((gist) =>
      file = gist.files?[@filename]
      unless file?
        return {} if allowMissing
        throw new Error('Gist 中没有 SwitchyOmega.json，请重新选择同步方向。')
      content = if file.truncated
        unless /^https:\/\/gist\.githubusercontent\.com\//.test(file.raw_url)
          throw new Error('Gist 原始文件地址无效。')
        @_request(file.raw_url, 'GET', null, true)
      else
        Promise.resolve(file.content)
      content.then (text) ->
        try
          options = JSON.parse(text)
        catch error
          throw new Error('SwitchyOmega.json 不是有效的 JSON 配置。')
        unless options?.schemaVersion in [1, 2]
          throw new Error('SwitchyOmega.json 的配置版本不受支持。')
        return options
    ).then (options) =>
      if options.schemaVersion
        changes = {}
        for own key, value of @_items when not (key of options)
          changes[key] = undefined
        for own key, value of options
          if JSON.stringify(value) != JSON.stringify(@_items[key])
            changes[key] = value
        @_items = JSON.parse(JSON.stringify(options))
        for watcher in @_watchers
          selected = {}
          for own key, value of changes
            if not watcher.keys? or key in watcher.keys
              selected[key] = value
          watcher.callback(selected) if Object.keys(selected).length
      @state.set({lastGistSync: Date.now(), lastGistError: ''}).return(options)

  inspect: -> @_enqueue => @_read(true)

  idle: -> @_queue

  get: (keys) ->
    @_enqueue =>
      @_read().then (options) ->
        return options unless keys?
        result = {}
        if typeof keys == 'string'
          result[keys] = options[keys]
        else if Array.isArray(keys)
          result[key] = options[key] for key in keys
        else
          for own key, value of keys
            result[key] = options[key] ? value
        return result

  _write: (options) ->
    files = {}
    files[@filename] = {content: JSON.stringify(options, null, 2)}
    @_request(@_url(), 'PATCH', {files}).then =>
      @_items = JSON.parse(JSON.stringify(options))
      @state.set({lastGistSync: Date.now(), lastGistError: ''})

  apply: ({set, remove}) ->
    @_enqueue =>
      @_read().then (options) =>
        changes = {}
        changes[key] = value for own key, value of set
        changes[key] = undefined for key in remove
        operations = Storage.operationsForChanges(
          changes, base: options, merge: @merge)
        options[key] = value for own key, value of operations.set
        delete options[key] for key in operations.remove
        return unless Object.keys(operations.set).length or
          operations.remove.length
        @_write(options)

  set: (items) -> @apply({set: items, remove: []})

  remove: (keys) ->
    if not keys?
      return @_enqueue => @_write({schemaVersion: 2})
    keys = [keys] unless Array.isArray(keys)
    @apply({set: {}, remove: keys})

  replace: (options) ->
    @_enqueue => @_write(options)

  watch: (keys, callback) ->
    keys = [keys] if typeof keys == 'string'
    watcher = {keys, callback}
    @_watchers.push(watcher)
    unless @_alarmListener?
      @_alarmListener = (alarm) =>
        return unless alarm.name == 'omega.gistSync'
        @get(null).catch(-> null)
      chrome.alarms.onAlarm.addListener(@_alarmListener)
      chrome.alarms.create('omega.gistSync', {periodInMinutes: 5})
    return =>
      index = @_watchers.indexOf(watcher)
      @_watchers.splice(index, 1) if index >= 0
      unless @_watchers.length
        chrome.alarms.onAlarm.removeListener(@_alarmListener)
        chrome.alarms.clear('omega.gistSync')
        @_alarmListener = null

module.exports = GistStorage
