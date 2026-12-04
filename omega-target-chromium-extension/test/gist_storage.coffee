chai = require 'chai'
should = chai.should()
OmegaTarget = require 'omega-target'
GistStorage = require '../src/module/gist_storage'
Storage = OmegaTarget.Storage

# 使用模拟请求，回归用例不访问真实 GitHub，也不需要真实凭据。
describe 'Gist 同步存储', ->
  requests = null
  responses = null
  store = null
  state = null
  local = null
  previousXhr = null
  previousChrome = null
  alarmListener = null
  removedListener = null
  clearedAlarm = null

  class FakeRequest
    open: (@method, @url) -> @headers = {}
    setRequestHeader: (key, value) -> @headers[key] = value
    send: (@body) ->
      requests.push(this)
      response = responses.shift()
      throw new Error('未设置模拟响应。') unless response
      setTimeout((=>
        @status = response.status || 200
        @responseText = if typeof response.body == 'string'
          response.body
        else
          JSON.stringify(response.body)
        @onload()
      ), 0)

  gist = (options) ->
    files:
      'SwitchyOmega.json': {content: JSON.stringify(options)}

  beforeEach ->
    requests = []
    responses = []
    alarmListener = removedListener = clearedAlarm = null
    previousXhr = global.XMLHttpRequest
    previousChrome = global.chrome
    global.XMLHttpRequest = FakeRequest
    global.chrome =
      alarms:
        create: (name, options) -> name.should.equal('omega.gistSync')
        clear: (name) -> clearedAlarm = name
        onAlarm:
          addListener: (listener) -> alarmListener = listener
          removeListener: (listener) -> removedListener = listener
    state = new Storage()
    state.set({gistId: 'abcdef', gistToken: '测试Token'})
    local = new Storage()
    local.set({schemaVersion: 2})
    store = new GistStorage(state, local)

  afterEach ->
    global.XMLHttpRequest = previousXhr
    global.chrome = previousChrome

  optionsManager = (options) ->
    local.set(options)
    manager = Object.create(OmegaTarget.Options.prototype)
    manager._options = options
    manager._storage = local
    manager._state = state
    manager.log = {method: (-> null), error: (-> null)}
    manager.sync = new OmegaTarget.OptionsSync(store)
    manager.sync.enabled = false
    manager.sync.transformValue = OmegaTarget.Options.transformValueForSync
    store.merge = manager.sync.merge
    manager.init = -> local.get(null)
    return manager

  it '首次连接时允许文件尚未创建，普通同步则报告缺失', ->
    responses.push({body: {files: {}}}, {body: {files: {}}})
    store.inspect().then((options) ->
      options.should.eql({})
      store.get(null)
    ).then((-> throw new Error('缺失文件应当失败。')), (error) ->
      error.message.should.contain('没有 SwitchyOmega.json')
    )

  it '拒绝损坏的配置并记录错误，不上传任何文件', ->
    responses.push({body: {files: {'SwitchyOmega.json': {content: '{'}}}})
    store.get(null).then((-> throw new Error('损坏配置应当失败。')),
      (error) ->
        error.message.should.contain('不是有效的 JSON')
        requests.length.should.equal(1)
        state.get('lastGistError').then (result) ->
          result.lastGistError.should.equal(error.message)
    )

  it '读取被截断的文件时下载完整的原始内容', ->
    rawUrl = 'https://gist.githubusercontent.com/user/abcdef/raw/settings'
    responses.push({body: {files: {'SwitchyOmega.json': {
      truncated: true, raw_url: rawUrl
    }}}}, {body: '{"schemaVersion":2,"-showInspectMenu":true}'})
    store.get(null).then (options) ->
      options['-showInspectMenu'].should.equal(true)
      requests[1].url.should.equal(rawUrl)
      requests[1].headers.Authorization.should.equal('Bearer 测试Token')

  it '合并远端的新版本，并在同一次上传中应用修改和删除', ->
    store.merge = new OmegaTarget.OptionsSync().merge
    remote = {
      schemaVersion: 2
      '+a': {revision: '3', name: '远端新版本'}
      '+b': {revision: '1'}
    }
    responses.push({body: gist(remote)}, {body: {}})
    store.apply({
      set: {'+a': {revision: '2', name: '本地旧版本'}, '-showInspectMenu': true}
      remove: ['+b']
    }).then ->
      requests.length.should.equal(2)
      requests[1].method.should.equal('PATCH')
      payload = JSON.parse(requests[1].body)
      Object.keys(payload).should.eql(['files'])
      Object.keys(payload.files).should.eql(['SwitchyOmega.json'])
      options = JSON.parse(payload.files['SwitchyOmega.json'].content)
      options['+a'].should.eql(remote['+a'])
      should.not.exist(options['+b'])
      options['-showInspectMenu'].should.equal(true)

  it '从本地快照识别远端删除，并在停用后移除检查监听器', ->
    local.set({'+removed': {revision: '1'}})
    store = new GistStorage(state, local)
    received = null
    stop = store.watch(null, (changes) -> received = changes)
    responses.push({body: gist({schemaVersion: 2})})
    store.get(null).then ->
      Object.keys(received).should.eql(['+removed'])
      should.not.exist(received['+removed'])
      stop()
      removedListener.should.equal(alarmListener)
      clearedAlarm.should.equal('omega.gistSync')
      store._watchers.length.should.equal(0)

  it '接受 Gist 链接，将凭据与上传配置分开保存', ->
    store.configure({
      gistId: 'https://gist.github.com/user/abcdef/'
      gistToken: '另一个测试Token'
    }).then((config) ->
      config.gistId.should.equal('abcdef')
      responses.push({body: {}})
      store.replace({schemaVersion: 2, '-showInspectMenu': true})
    ).then ->
      requests[0].url.should.equal('https://api.github.com/gists/abcdef')
      requests[0].body.should.not.contain('测试Token')
      payload = JSON.parse(requests[0].body)
      Object.keys(payload.files).should.eql(['SwitchyOmega.json'])

  it 'Token 无效时保留本地配置', ->
    responses.push({status: 401, body: {message: 'Bad credentials'}})
    store.get(null).then((-> throw new Error('无效 Token 应当失败。')),
      (error) ->
        error.message.should.contain('Token 无效')
        local.get(null).then (options) -> options.should.eql({schemaVersion: 2})
    )

  it '发现远端已有配置时等待选择，不修改本机或远端配置', ->
    original = {schemaVersion: 2, '-showInspectMenu': false}
    manager = optionsManager(original)
    responses.push({body: gist({schemaVersion: 2, '-showInspectMenu': true})})
    manager.setOptionsSync(true, {
      gistId: 'abcdef', gistToken: '测试Token'
    }).then(-> state.get('syncOptions')).then((result) ->
      result.syncOptions.should.equal('conflict')
      manager.sync.enabled.should.equal(false)
      requests.length.should.equal(1)
      local.get(null)
    ).then (options) -> options.should.eql(original)

  it '选择远端后替换本机配置，不反向上传旧配置', ->
    remote = {schemaVersion: 2, '-showInspectMenu': true}
    manager = optionsManager({schemaVersion: 2, '+local': {revision: '1'}})
    responses.push({body: gist(remote)})
    manager.setOptionsSync(true, {
      gistId: 'abcdef', gistToken: '测试Token', force: true
    }).then(-> local.get(null)).then((options) ->
      options.should.eql(remote)
      manager.sync.enabled.should.equal(true)
      requests.length.should.equal(1)
      state.get('syncOptions')
    ).then (result) -> result.syncOptions.should.equal('sync')

  it '远端尚无配置时上传本机配置，排除本地凭据及禁用的情景模式', ->
    manager = optionsManager({
      schemaVersion: 2
      '+local': {revision: '1', name: 'local', profileType: 'FixedProfile'}
      '+disabled': {revision: '1', syncOptions: 'disabled'}
    })
    responses.push({body: {files: {}}}, {body: {}})
    manager.setOptionsSync(true, {
      gistId: 'abcdef', gistToken: '测试Token'
    }).then ->
      manager.sync.enabled.should.equal(true)
      requests.length.should.equal(2)
      requests[1].body.should.not.contain('测试Token')
      payload = JSON.parse(requests[1].body)
      options = JSON.parse(payload.files['SwitchyOmega.json'].content)
      options.should.eql({schemaVersion: 2, '+local': {
        revision: '1', name: 'local', profileType: 'FixedProfile'
      }})

  it '明确上传本机配置时覆盖远端，保留 Gist 中的其他文件', ->
    manager = optionsManager({schemaVersion: 2, '-showInspectMenu': false})
    responses.push({body: gist({schemaVersion: 2})}, {body: {}})
    manager.resetOptionsSync({
      gistId: 'abcdef', gistToken: '测试Token'
    }).then ->
      manager.sync.enabled.should.equal(true)
      payload = JSON.parse(requests[1].body)
      Object.keys(payload.files).should.eql(['SwitchyOmega.json'])
      options = JSON.parse(payload.files['SwitchyOmega.json'].content)
      options['-showInspectMenu'].should.equal(false)

  it '启动时读取失败后保留本机配置，不排队上传整份旧配置', ->
    original = {schemaVersion: 2, '-showInspectMenu': true}
    manager = optionsManager(original)
    delete manager.init
    manager.sync.enabled = true
    manager._watch = -> -> null
    manager.applyProfile = -> OmegaTarget.Promise.resolve()
    responses.push({status: 403, body: {message: 'Forbidden'}})
    manager.init().then((options) ->
      options.should.eql(original)
      manager._syncReadFailed.should.equal(true)
      manager.sync.pendingChanges().should.eql({})
      should.not.exist(manager.sync._timeout)
      requests.length.should.equal(1)
    ).finally ->
      manager._syncWatchStop?()
      manager.sync.stop()
