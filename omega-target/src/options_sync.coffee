### @module omega-target/options_sync ###
Promise = require 'bluebird'
Storage = require './storage'
Log = require './log'
{Revision} = require 'omega-pac'
jsondiffpatch = require 'jsondiffpatch'
TokenBucket = require('limiter').TokenBucket

class OptionsSync
  @TokenBucket: TokenBucket

  _timeout: null
  _bucket: null
  _waiting: false

  ###*
  # The debounce timeout (ms) for requestPush scheduling. See requestPush.
  # @type number
  ###
  debounce: 1000

  ###*
  # The throttling timeout (ms) for watchAndPull. See watchAndPull.
  # @type number
  ###
  pullThrottle: 1000

  ###*
  # The remote storage of syncing.
  # @type Storage
  ###
  storage: null

  constructor: (@storage, @_bucket) ->
    @_pending = {}
    @_bucket ?= new TokenBucket(10, 10, 'minute', null)

  ###*
  # Transform storage values for syncing. The default implementation applies no
  # transformation, but the behavior can be altered by assigning to this field.
  # Note: Transformation is applied before merging.
  # @param {{}} value The value to transform
  # @param {{}} key The key of the item
  # @returns {{}} The transformed value
  ###
  transformValue: (v) -> v

  ###*
  # Merge newVal and oldVal of a given key. The default implementation choose
  # between newVal and oldVal based on the following rules:
  # 1. Choose oldVal if syncOptions is 'disabled' in either oldVal or newVal.
  # 2. Choose oldVal if it has a revision newer than or equal to that of newVal.
  # 3. Choose oldVal if it deeply equals newVal.
  # 4. Otherwise, choose newVal.
  #
  # @param {string} key The key of the item
  # @param {} newVal The new value
  # @param {} oldVal The old value
  # @returns {} The merged result
  ###
  merge: do ->
    diff = jsondiffpatch.create(
      objectHash: (obj) -> JSON.stringify(obj)
      textDiff: minLength: 1 / 0
    )
    return (key, newVal, oldVal) ->
      return oldVal if newVal == oldVal
      if oldVal?.syncOptions == 'disabled' or newVal?.syncOptions == 'disabled'
        return oldVal
      if oldVal?.revision? and newVal?.revision?
        result = Revision.compare(oldVal.revision, newVal.revision)
        return oldVal if result >= 0
      return oldVal unless diff.diff(oldVal, newVal)?
      return newVal

  ###*
  # Whether syncing is enabled or not. See requestPush for the effect.
  # @type boolean
  ###
  enabled: true

  ###*
  # Request pushing the changes to remote storage. The changes are cached first,
  # and then the actual write operations are scheduled if enabled is true.
  # The actual operation is delayed and debounced, combining continuous writes
  # in a short period into a single write operation.
  # @param {Object.<string, {}>} changes A map from keys to values.
  ###
  requestPush: (changes) ->
    clearTimeout(@_timeout) if @_timeout?
    for own key, value of changes
      if typeof value != 'undefined'
        value = @transformValue(value, key)
        continue if typeof value == 'undefined'
      @_pending[key] = value
    return unless @enabled
    @_timeout = setTimeout(@_doPush.bind(this), @debounce)

  ###*
  # Returning the pending changes not written to the remote storage.
  # @returns {Object.<string, {}>} The pending changes.
  ###
  pendingChanges: -> @_pending

  stop: ->
    @enabled = false
    clearTimeout(@_timeout) if @_timeout?
    @_timeout = null
    @_pending = {}
    @storage.idle?() || Promise.resolve()

  _doPush: ->
    @_timeout = null
    return unless @enabled
    return if @_waiting
    @_waiting = true
    @_bucket.removeTokens 1, =>
      unless @enabled
        @_waiting = false
        return
      changes = @_pending
      @_pending = {}
      @storage.get(null).then((base) =>
        return unless @enabled
        Storage.operationsForChanges(changes, base: base, merge: @merge)
      ).then((operations) =>
        return unless operations? and @enabled
        @_logOperations('OptionsSync::push', operations)
        @storage.apply(operations)
      ).catch((error) =>
        # 保留失败的变更，新产生的本地变更优先。
        for own key, value of changes when not (key of @_pending)
          @_pending[key] = value
        Log.error('OptionsSync::push', error)
        if @enabled
          clearTimeout(@_timeout) if @_timeout?
          @_timeout = setTimeout(@_doPush.bind(this), 30000)
      ).finally =>
        @_waiting = false
        if @enabled and not @_timeout? and Object.keys(@_pending).length
          @requestPush({})

  _logOperations: (text, operations) ->
    if Object.keys(operations.set).length
      Log.log(text + '::set', operations.set)
    if operations.remove.length
      Log.log(text + '::remove', operations.remove)

  ###*
  # Pull the remote storage for changes, and write them to local.
  # @param {Storage} local The local storage to be written to
  # @returns {function} Calling the returned function will stop watching.
  ###
  copyTo: (local) ->
    Promise.join local.get(null), @storage.get(null), (base, changes) =>
      for own key of base when not (key of changes)
        if key[0] == '+' and not base[key]?.syncOptions == 'disabled'
          changes[key] = undefined
      local.apply(
        changes: changes
        base: base
        merge: @merge
      ).then (operations) =>
        @_logOperations('OptionsSync::copyTo', operations)

  ###*
  # Watch the remote storage for changes, and write them to local.
  # The actual writing is throttled by pullThrottle with initial delay.
  # @param {Storage} local The local storage to be written to
  # @returns {function} Calling the returned function will stop watching.
  ###
  watchAndPull: (local) ->
    stopped = false
    pullScheduled = null
    pull = {}
    doPull = =>
      local.get(null).then((base) =>
        changes = pull
        pull = {}
        pullScheduled = null
        Storage.operationsForChanges(changes, base: base, merge: @merge)
      ).then (operations) =>
        return if stopped
        @_logOperations('OptionsSync::pull', operations)
        local.apply(operations)

    stop = @storage.watch null, (changes) =>
      for own key, value of changes
        pull[key] = value
      return if pullScheduled?
      pullScheduled = setTimeout(doPull, @pullThrottle)
    return ->
      stopped = true
      stop()
      clearTimeout(pullScheduled) if pullScheduled?

module.exports = OptionsSync
