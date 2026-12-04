angular.module('omega').controller 'IoCtrl', ($scope, $rootScope,
  $window, $http, $interval, omegaTarget, downloadFile) ->

  omegaTarget.state('web.restoreOnlineUrl').then (url) ->
    if url
      $scope.restoreOnlineUrl = url

  omegaTarget.state(['gistId', 'gistToken']).then ([gistId, gistToken]) ->
    $scope.gistId = gistId || ''
    $scope.gistToken = gistToken || ''

  refreshSyncState = ->
    omegaTarget.state([
      'syncOptions', 'lastGistSync', 'lastGistError'
    ]).then ([syncOptions, lastGistSync, lastGistError]) ->
      $scope.syncOptions = syncOptions
      $scope.lastGistSync = lastGistSync
      $scope.lastGistError = lastGistError
  refreshSyncState()
  statusTimer = $interval(refreshSyncState, 5000)
  $scope.$on '$destroy', -> $interval.cancel(statusTimer)

  $scope.exportOptions = ->
    $rootScope.applyOptionsConfirm().then ->
      plainOptions = angular.fromJson(angular.toJson($rootScope.options))
      content = JSON.stringify(plainOptions)
      blob = new Blob [content], {type: "text/plain;charset=utf-8"}
      downloadFile(blob, "OmegaOptions.bak")

  $scope.importSuccess = ->
    $rootScope.showAlert(
      type: 'success'
      i18n: 'options_importSuccess'
      message: 'Options imported.'
    )

  $scope.restoreLocal = (content) ->
    $scope.restoringLocal = true
    $rootScope.resetOptions(content).then(( ->
      $scope.importSuccess()
    ), -> $scope.restoreLocalError()).finally ->
      $scope.restoringLocal = false

  $scope.restoreLocalError = ->
    $rootScope.showAlert(
      type: 'error'
      i18n: 'options_importFormatError'
      message: 'Invalid backup file!'
    )
  $scope.downloadError = ->
    $rootScope.showAlert(
      type: 'error'
      i18n: 'options_importDownloadError'
      message: 'Error downloading backup file!'
    )
  $scope.triggerFileInput = ->
    angular.element('#restore-local-file').click()
    return
  $scope.restoreOnline = ->
    omegaTarget.state('web.restoreOnlineUrl', $scope.restoreOnlineUrl)
    $scope.restoringOnline = true
    $http(
      method: 'GET'
      url: $scope.restoreOnlineUrl
      cache: false
      timeout: 10000
      responseType: "text"
    ).then(((result) ->
      $rootScope.resetOptions(result.data).then (->
        $scope.importSuccess()
      ), -> $scope.restoreLocalError()
    ), $scope.downloadError).finally ->
      $scope.restoringOnline = false

  changeSync = (action) ->
    $rootScope.applyOptionsConfirm().then ->
      $scope.syncBusy = true
      action().then(-> $window.location.reload()).catch((error) ->
        $rootScope.showAlert(
          type: 'error'
          message: error.message || String(error)
        )
        refreshSyncState()
      ).finally -> $scope.syncBusy = false

  $scope.enableOptionsSync = (force = false) ->
    changeSync ->
      omegaTarget.setOptionsSync(true, {
        gistId: $scope.gistId
        gistToken: $scope.gistToken
        force: force
      })

  $scope.disableOptionsSync = ->
    changeSync -> omegaTarget.setOptionsSync(false)

  $scope.resetOptionsSync = ->
    message = omegaTarget.getMessage('options_gistOverwriteConfirm')
    return unless $window.confirm(message)
    changeSync ->
      omegaTarget.resetOptionsSync({
        gistId: $scope.gistId
        gistToken: $scope.gistToken
      })
