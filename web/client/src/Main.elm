module Main exposing (main)

import Browser
import Duration
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Http
import Iso8601
import Json.Decode as Decode
import Json.Encode as Encode
import Jwt
import Mony
import Period
import Platform.Cmd as Cmd
import String
import Time
import TimeZone
import YearMonth exposing (YearMonthSelect(..))


timeZone : Time.Zone
timeZone =
    TimeZone.europe__berlin ()


main : Program ( String, Int ) Model Msg
main =
    Browser.element
        { init = init
        , view = view
        , update = update
        , subscriptions = subscriptions
        }


type alias Model =
    { periods : List Period.Period
    , periodAction : ModelPeriodAction
    , current : Period.Current
    , insert : Maybe ModelInsert
    , permission : Permission
    , currentTime : Time.Posix
    , hideBilled : Bool
    , viewBody : ViewBody
    , error : Maybe String
    , formComment : String
    , formLoginPassword : String
    , formYearMonth : YearMonth.YearMonthSelect
    }


type ModelPeriodAction
    = ActionNone
    | ActionEdit ModelEdit
    | ActionDelete Period.Period
    | ActionBilled ( String, List Period.Period )
    | ActionUnBilled ( String, List Period.Period )


type alias ModelInsert =
    { start : String -- This is the local time formatted for the datetime-local element. It does not have a timezone.
    , duration : String
    , comment : String
    , error : Maybe String
    }


type alias ModelEdit =
    { id : Period.ID
    , start : String
    , duration : String
    , billed : Bool
    , comment : String
    , error : Maybe String
    }


type Msg
    = CurrentTime Time.Posix
      -- Network responses
    | ReceivedData (Result Http.Error Period.State)
    | ReceivedActionResponse (Result Http.Error ())
      -- Authentication
    | InsertedLoginPassword String
    | ClickedLogin
    | ReceivedAuthResponse (Result Http.Error String)
    | ClickedLogout
      -- Navigation
    | SelectedYearMonthFilter String
    | ClickedBodyNav ViewBody
    | CheckedHideBilled Bool
      -- Current Period
    | ClickedStart
    | ClickedStop
    | InsertedCurrentComment String
      -- Add Period
    | ClickedAddPeriod
    | InsertedAddPeriodStartTime String
    | InsertedAddPeriodDuration String
    | InsertedAddPeriodComment String
    | ClickedAddPeriodUntilNow
    | ClickedAddPeriodSubmit
    | ClickedAddPeriodAbort
      -- Period Actions
    | ClickedActionContinue Period.Period
    | ClickedActionEdit Period.Period
    | ClickedActionDelete Period.Period
    | ClickedActionSubmit
    | ClickedActionAbort
    | InsertedActionEditStartTime String
    | InsertedActionEditDuration String
    | CheckedActionEditBilled Bool
    | InsertedActionEditComment String
    | ClickedActionBilled ( String, List Period.Period )
    | ClickedActionUnBilled ( String, List Period.Period )


init : ( String, Int ) -> ( Model, Cmd Msg )
init ( jwt, millis ) =
    let
        permission =
            permissionFromJWT jwt
    in
    ( emptyModel permission (Time.millisToPosix millis)
    , fetchDataCommand permission
    )


emptyModel : Permission -> Time.Posix -> Model
emptyModel permission time =
    { periods = []
    , periodAction = ActionNone
    , current = Period.Stopped
    , permission = permission
    , currentTime = time
    , hideBilled = True
    , viewBody = ViewPeriods
    , error = Nothing
    , formComment = ""
    , insert = Nothing
    , formLoginPassword = ""
    , formYearMonth = YearMonth.All
    }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        CurrentTime newTime ->
            ( { model | currentTime = newTime }
            , Cmd.none
            )

        -- Network responses
        ReceivedData response ->
            case response of
                Ok state ->
                    ( { model
                        | periods = state.periods
                        , current = state.current
                        , formComment = Period.stateComment state
                        , error = Nothing
                      }
                    , Cmd.none
                    )

                Err e ->
                    ( cleanModelWithError model (buildHTTPResponseErrorMessage e)
                    , Cmd.none
                    )

        ReceivedActionResponse response ->
            case response of
                Ok _ ->
                    -- If an action returns 200, then reload all data.
                    ( model
                    , fetchDataCommand model.permission
                    )

                Err e ->
                    ( cleanModelWithError model (buildHTTPResponseErrorMessage e)
                    , Cmd.none
                    )

        -- Authentication
        InsertedLoginPassword password ->
            ( { model | formLoginPassword = password }
            , Cmd.none
            )

        ClickedLogin ->
            ( { model | formLoginPassword = "" }
            , authRequest ReceivedAuthResponse model.formLoginPassword
            )

        ReceivedAuthResponse response ->
            case response of
                Ok permissionLevel ->
                    ( { model | permission = permissionFromString permissionLevel }
                    , Period.fetch ReceivedData
                    )

                Err e ->
                    ( cleanModelWithError model (buildHTTPResponseErrorMessage e)
                    , Cmd.none
                    )

        ClickedLogout ->
            ( { model | permission = PermissionNone }
            , Http.get
                { url = "/api/auth/logout"
                , expect = Http.expectWhatever ReceivedActionResponse
                }
            )

        -- Navigation
        SelectedYearMonthFilter selectAttr ->
            ( { model | formYearMonth = YearMonth.fromSelectAttr selectAttr }
            , Cmd.none
            )

        ClickedBodyNav value ->
            ( { model | viewBody = value }
            , Cmd.none
            )

        CheckedHideBilled hide ->
            ( { model | hideBilled = hide }
            , Cmd.none
            )

        -- Current Period
        ClickedStart ->
            ( model
            , startStopRequest "start" ReceivedActionResponse model.formComment
            )

        ClickedStop ->
            ( model
            , startStopRequest "stop" ReceivedActionResponse model.formComment
            )

        InsertedCurrentComment comment ->
            ( { model | formComment = comment }
            , Cmd.none
            )

        -- Add Period
        ClickedAddPeriod ->
            ( { model | insert = Just <| emptyModelInsert model.currentTime }
            , Cmd.none
            )

        InsertedAddPeriodStartTime startStr ->
            let
                insert =
                    modelInsert model
            in
            ( { model | insert = Just { insert | start = startStr } }
            , Cmd.none
            )

        InsertedAddPeriodDuration duration ->
            let
                insert =
                    modelInsert model
            in
            ( { model | insert = Just { insert | duration = duration } }
            , Cmd.none
            )

        InsertedAddPeriodComment comment ->
            let
                insert =
                    modelInsert model
            in
            ( { model | insert = Just { insert | comment = comment } }
            , Cmd.none
            )

        ClickedAddPeriodUntilNow ->
            let
                insert =
                    modelInsert model

                newInsert =
                    insert.duration
                        |> stringToDuration
                        |> Result.map
                            (\duration -> Duration.subtractFrom model.currentTime duration)
                        |> Result.map
                            (\time -> { insert | start = formatTimeForInputDateTimeLocal time, error = Nothing })
                        |> handleError
                            (\errMSG -> { insert | error = Just errMSG })
            in
            ( { model | insert = Just newInsert }
            , Cmd.none
            )

        ClickedAddPeriodSubmit ->
            let
                insert =
                    modelInsert model

                mayDuration =
                    stringToDuration insert.duration
                        |> Result.mapError (\_ -> "Duration is wrong")

                mayStart =
                    localStringToPosix timeZone insert.start
                        |> Result.mapError (\_ -> "Start is wrong")

                insertCmd =
                    Result.map2
                        (\duration start -> addPeriodRequest ReceivedActionResponse start duration insert.comment)
                        mayDuration
                        mayStart
            in
            case insertCmd of
                Ok cmd ->
                    ( { model | insert = Nothing }
                    , cmd
                    )

                Err errMSG ->
                    ( { model | insert = Just { insert | error = Just errMSG } }
                    , Cmd.none
                    )

        ClickedAddPeriodAbort ->
            ( { model | insert = Nothing }
            , Cmd.none
            )

        --Period Actions
        ClickedActionContinue period ->
            ( model
            , startStopRequest "start" ReceivedActionResponse period.comment
            )

        ClickedActionEdit period ->
            ( { model | periodAction = ActionEdit <| modelEdit period }
            , Cmd.none
            )

        ClickedActionDelete period ->
            ( { model | periodAction = ActionDelete period }
            , Cmd.none
            )

        ClickedActionSubmit ->
            case model.periodAction of
                ActionEdit ep ->
                    let
                        mayDuration =
                            stringToDuration ep.duration
                                |> Result.mapError (\_ -> "Duration is wrong")

                        mayStart =
                            localStringToPosix timeZone ep.start
                                |> Result.mapError (\_ -> "Start is wrong")

                        editCmd =
                            Result.map2
                                (\duration start -> editPeriodRequest ReceivedActionResponse ep.id start duration ep.billed ep.comment)
                                mayDuration
                                mayStart
                    in
                    case editCmd of
                        Ok cmd ->
                            ( { model | periodAction = ActionNone }
                            , cmd
                            )

                        Err err ->
                            ( { model | periodAction = ActionEdit { ep | error = Just err } }
                            , Cmd.none
                            )

                ActionDelete period ->
                    ( { model | periodAction = ActionNone }
                    , deletePeriodRequest ReceivedActionResponse period.id
                    )

                ActionBilled ( _, periods ) ->
                    ( { model | periodAction = ActionNone }
                    , billPeriodsRequest ReceivedActionResponse (List.map .id periods) True
                    )

                ActionUnBilled ( _, periods ) ->
                    ( { model | periodAction = ActionNone }
                    , billPeriodsRequest ReceivedActionResponse (List.map .id periods) False
                    )

                _ ->
                    ( model
                    , Cmd.none
                    )

        ClickedActionAbort ->
            ( { model | periodAction = ActionNone }
            , Cmd.none
            )

        InsertedActionEditComment comment ->
            case model.periodAction of
                ActionEdit ep ->
                    ( { model | periodAction = ActionEdit { ep | comment = comment } }
                    , Cmd.none
                    )

                _ ->
                    ( model
                    , Cmd.none
                    )

        InsertedActionEditStartTime start ->
            case model.periodAction of
                ActionEdit ep ->
                    ( { model | periodAction = ActionEdit { ep | start = start } }
                    , Cmd.none
                    )

                _ ->
                    ( model
                    , Cmd.none
                    )

        InsertedActionEditDuration duration ->
            case model.periodAction of
                ActionEdit ep ->
                    ( { model | periodAction = ActionEdit { ep | duration = duration } }
                    , Cmd.none
                    )

                _ ->
                    ( model
                    , Cmd.none
                    )

        CheckedActionEditBilled billed ->
            case model.periodAction of
                ActionEdit ep ->
                    ( { model | periodAction = ActionEdit { ep | billed = billed } }
                    , Cmd.none
                    )

                _ ->
                    ( model
                    , Cmd.none
                    )

        ClickedActionBilled periods ->
            ( { model | periodAction = ActionBilled periods }
            , Cmd.none
            )

        ClickedActionUnBilled periods ->
            ( { model | periodAction = ActionUnBilled periods }
            , Cmd.none
            )


handleError : (x -> a) -> Result x a -> a
handleError fn result =
    case result of
        Ok v ->
            v

        Err err ->
            fn err


buildHTTPResponseErrorMessage : Http.Error -> String
buildHTTPResponseErrorMessage httpError =
    case httpError of
        Http.BadUrl message ->
            message

        Http.Timeout ->
            "Server is taking too long to respond. Please try again later."

        Http.NetworkError ->
            "Unable to reach server."

        Http.BadStatus statusCode ->
            "Request failed with status code: " ++ String.fromInt statusCode

        Http.BadBody message ->
            message


cleanModelWithError : Model -> String -> Model
cleanModelWithError model err =
    let
        cleanModel =
            emptyModel model.permission model.currentTime
    in
    { cleanModel
        | error = Just err
    }


emptyModelInsert : Time.Posix -> ModelInsert
emptyModelInsert currentTime =
    { duration = ""
    , comment = ""
    , start = formatTimeForInputDateTimeLocal currentTime
    , error = Nothing
    }


modelInsert : Model -> ModelInsert
modelInsert model =
    model.insert
        |> Maybe.withDefault (emptyModelInsert model.currentTime)


modelEdit : Period.Period -> ModelEdit
modelEdit period =
    { id = period.id
    , start = formatTimeForInputDateTimeLocal period.start
    , duration = period.duration |> durationToString
    , billed = period.billed
    , comment = period.comment
    , error = Nothing
    }


stringToDuration : String -> Result String Duration.Duration
stringToDuration =
    String.toFloat
        >> Result.fromMaybe "Duration has to be a number"
        >> Result.map Duration.minutes


durationToString : Duration.Duration -> String
durationToString =
    Duration.inMinutes
        >> String.fromFloat


fetchDataCommand : Permission -> Cmd Msg
fetchDataCommand perm =
    case perm of
        PermissionNone ->
            Cmd.none

        _ ->
            Period.fetch ReceivedData



-- Auth and permission handling


type Permission
    = PermissionWrite
    | PermissionRead
    | PermissionNone


permissionFromString : String -> Permission
permissionFromString permStr =
    case String.trim permStr of
        "write" ->
            PermissionWrite

        "read" ->
            PermissionRead

        _ ->
            PermissionNone


permissionFromJWT : String -> Permission
permissionFromJWT token =
    let
        decoder =
            Decode.field "level" Decode.string
    in
    Jwt.decodeToken decoder token
        |> Result.andThen (permissionFromString >> Result.Ok)
        |> Result.withDefault PermissionNone


authRequest : (Result Http.Error String -> Msg) -> String -> Cmd Msg
authRequest result pass =
    Http.post
        { url = "/api/auth"
        , body =
            Http.jsonBody (Encode.object [ ( "password", Encode.string pass ) ])
        , expect = Http.expectString result
        }



-- Action requests


startStopRequest : String -> (Result Http.Error () -> Msg) -> String -> Cmd Msg
startStopRequest startStop result comment =
    Http.post
        { url = "/api/" ++ startStop
        , body =
            Http.jsonBody
                (Encode.object
                    [ ( "comment", Encode.string comment ) ]
                )
        , expect = Http.expectWhatever result
        }


addPeriodRequest : (Result Http.Error () -> Msg) -> Time.Posix -> Duration.Duration -> String -> Cmd Msg
addPeriodRequest result start duration comment =
    Http.post
        { url = "/api/period"
        , body = Http.jsonBody (periodEncoder start duration False comment)
        , expect = Http.expectWhatever result
        }


editPeriodRequest : (Result Http.Error () -> Msg) -> Period.ID -> Time.Posix -> Duration.Duration -> Bool -> String -> Cmd Msg
editPeriodRequest result id start duration billed comment =
    Http.request
        { method = "PUT"
        , headers = []
        , url = "/api/period/" ++ Period.idToString id
        , body = Http.jsonBody (periodEncoder start duration billed comment)
        , expect = Http.expectWhatever result
        , timeout = Nothing
        , tracker = Nothing
        }


periodEncoder : Time.Posix -> Duration.Duration -> Bool -> String -> Encode.Value
periodEncoder start duration billed comment =
    Encode.object
        [ ( "start", (Time.posixToMillis start // 1000) |> Encode.int )
        , ( "duration", (Duration.inSeconds duration |> round) |> Encode.int )
        , ( "billed", Encode.bool billed )
        , ( "comment", Encode.string comment )
        ]


deletePeriodRequest : (Result Http.Error () -> Msg) -> Period.ID -> Cmd Msg
deletePeriodRequest result id =
    Http.request
        { method = "DELETE"
        , headers = []
        , url = "/api/period/" ++ Period.idToString id
        , body = Http.emptyBody
        , expect = Http.expectWhatever result
        , timeout = Nothing
        , tracker = Nothing
        }


billPeriodsRequest : (Result Http.Error () -> Msg) -> List Period.ID -> Bool -> Cmd Msg
billPeriodsRequest result ids billed =
    Http.request
        { method = "POST"
        , headers = []
        , url = "/api/billed"
        , body = Http.jsonBody (billedEncoder ids billed)
        , expect = Http.expectWhatever result
        , timeout = Nothing
        , tracker = Nothing
        }


billedEncoder : List Period.ID -> Bool -> Encode.Value
billedEncoder ids billed =
    Encode.object
        [ ( "ids", Encode.list Period.idEncoder ids )
        , ( "billed", Encode.bool billed )
        ]



-- view Helpers


formatTimeForInputDateTimeLocal : Time.Posix -> String
formatTimeForInputDateTimeLocal time =
    -- YYYY
    toPaddedString 4 (Time.toYear timeZone time)
        ++ "-"
        -- MM
        ++ toPaddedString 2 (YearMonth.monthToInt (Time.toMonth timeZone time))
        ++ "-"
        -- DD
        ++ toPaddedString 2 (Time.toDay timeZone time)
        ++ "T"
        -- HH
        ++ toPaddedString 2 (Time.toHour timeZone time)
        ++ ":"
        -- mm
        ++ toPaddedString 2 (Time.toMinute timeZone time)


formatTimeForUser : Time.Posix -> String
formatTimeForUser time =
    -- YYYY
    toPaddedString 4 (Time.toYear timeZone time)
        ++ "-"
        -- MM
        ++ toPaddedString 2 (YearMonth.monthToInt (Time.toMonth timeZone time))
        ++ "-"
        -- DD
        ++ toPaddedString 2 (Time.toDay timeZone time)
        ++ " "
        -- HH
        ++ toPaddedString 2 (Time.toHour timeZone time)
        ++ ":"
        -- mm
        ++ toPaddedString 2 (Time.toMinute timeZone time)


millisFromPosix : Time.Zone -> Time.Posix -> Int
millisFromPosix zone posix =
    Time.toHour zone posix * 3600000 + Time.toMinute zone posix * 60000 + Time.toSecond zone posix * 1000 + Time.toMillis zone posix


localStringToPosix : Time.Zone -> String -> Result String Time.Posix
localStringToPosix tz str =
    case Iso8601.toTime str of
        Ok wrongPosix ->
            let
                utcMilli =
                    millisFromPosix Time.utc wrongPosix

                localMilli =
                    millisFromPosix tz wrongPosix

                diff =
                    utcMilli - localMilli

                correctPosix =
                    Time.posixToMillis wrongPosix |> (+) diff |> Time.millisToPosix
            in
            Ok correctPosix

        Err _ ->
            Err "Invalid time string"


toPaddedString : Int -> Int -> String
toPaddedString digits value =
    String.padLeft digits '0' (String.fromInt value)


{-| intToFormattedString converts an int to a string that has a . at every third
place.
-}
toFormattedString : Int -> String
toFormattedString int =
    int
        |> String.fromInt
        |> String.foldr
            (\c acc ->
                let
                    last =
                        List.head acc |> Maybe.withDefault ""
                in
                if String.length last == 3 then
                    String.fromChar c :: acc

                else
                    String.cons c last :: List.drop 1 acc
            )
            []
        |> String.join "."


centToString : Int -> String
centToString euroCent =
    let
        euroString =
            toFormattedString (euroCent // 100)

        cent =
            remainderBy 100 euroCent
    in
    euroString ++ "," ++ toPaddedString 2 cent ++ " €"


durationToMonyString : Duration.Duration -> String
durationToMonyString duration =
    Mony.durationToCent duration
        |> centToString


combineDurations : List Duration.Duration -> Duration.Duration
combineDurations durations =
    durations
        |> List.map Duration.inMilliseconds
        |> List.foldl (+) 0
        |> Duration.milliseconds


type CombinedBool
    = CombinedTrue
    | CombinedSome
    | CombinedFalse
    | CombinedEmpty


combineBool : List Bool -> CombinedBool
combineBool bools =
    List.foldl
        (\v acc ->
            case acc of
                CombinedEmpty ->
                    if v then
                        CombinedTrue

                    else
                        CombinedFalse

                CombinedSome ->
                    CombinedSome

                CombinedTrue ->
                    if v then
                        CombinedTrue

                    else
                        CombinedSome

                CombinedFalse ->
                    if v then
                        CombinedSome

                    else
                        CombinedFalse
        )
        CombinedEmpty
        bools


combinedBoolToString : CombinedBool -> String
combinedBoolToString bools =
    case bools of
        CombinedTrue ->
            boolToString True

        CombinedFalse ->
            boolToString False

        CombinedEmpty ->
            "??"

        CombinedSome ->
            "Teilweise"


durationToTimeString : Duration.Duration -> String
durationToTimeString duration =
    let
        ( hours, minutes ) =
            Mony.durationInHourMinutes duration
    in
    String.fromInt hours ++ ":" ++ toPaddedString 2 minutes


canWrite : Permission -> Html Msg -> Html Msg
canWrite permission html =
    case permission of
        PermissionWrite ->
            html

        _ ->
            text ""


htmlList : List (Html msg) -> Html msg
htmlList list =
    div []
        list



-- View


view : Model -> Html Msg
view model =
    case model.error of
        Just err ->
            div [] [ text err ]

        Nothing ->
            case model.permission of
                PermissionNone ->
                    viewLogin model.formLoginPassword

                _ ->
                    viewPage model


viewLogin : String -> Html Msg
viewLogin pass =
    htmlList
        [ h5 [] [ text "Login" ]
        , input
            [ type_ "password"
            , value pass
            , onInput InsertedLoginPassword
            ]
            []
        , button [ class "btn btn-primary", onClick ClickedLogin ] [ text "Anmelden" ]
        ]


viewPage : Model -> Html Msg
viewPage model =
    htmlList
        [ canWrite model.permission <| viewCurrent model.currentTime model.current model.formComment
        , canWrite model.permission <| viewInsert model.insert
        , viewBody model
        , viewFooter
        ]


type StartStop
    = Start
    | Stop


viewCurrent : Time.Posix -> Period.Current -> String -> Html Msg
viewCurrent currentTime current insertedComment =
    case current of
        Period.Stopped ->
            viewStartStopForm Start insertedComment

        Period.Started startTime _ ->
            htmlList
                [ viewStartStopForm Stop insertedComment
                , viewStartStopInfo
                    startTime
                    (Duration.from startTime currentTime |> durationToMonyString)
                ]


viewStartStopForm : StartStop -> String -> Html Msg
viewStartStopForm startStop comment =
    let
        ( event, buttonText ) =
            case startStop of
                Start ->
                    ( ClickedStart
                    , "Start"
                    )

                Stop ->
                    ( ClickedStop
                    , "Stop"
                    )
    in
    htmlList
        [ button [ class "btn btn-primary", onClick event ] [ text buttonText ]
        , input
            [ id "comment"
            , type_ "text"
            , value comment
            , onInput InsertedCurrentComment
            ]
            []
        ]


viewStartStopInfo : Time.Posix -> String -> Html Msg
viewStartStopInfo startTime mony =
    text ("Gestartet um " ++ formatTimeForUser startTime ++ " = " ++ mony)


viewInsert : Maybe ModelInsert -> Html Msg
viewInsert maybeInsert =
    case maybeInsert of
        Nothing ->
            div [ class "btn btn-secondary", onClick ClickedAddPeriod ] [ text "Einfügen" ]

        Just insert ->
            htmlList
                [ input [ type_ "datetime-local", value insert.start, onInput InsertedAddPeriodStartTime ] []
                , input
                    [ type_ "text"
                    , placeholder "minuten"
                    , value insert.duration
                    , onInput InsertedAddPeriodDuration
                    ]
                    []
                , button [ class "btn btn-secondary", onClick ClickedAddPeriodUntilNow, title "Setze Start auf jetzt beenden" ] [ text "↺" ]
                , input
                    [ id "comment"
                    , type_ "text"
                    , placeholder "Kommentar"
                    , value insert.comment
                    , onInput InsertedAddPeriodComment
                    ]
                    []
                , button [ class "btn btn-primary", onClick ClickedAddPeriodSubmit ] [ text "Insert" ]
                , button [ type_ "button", class "btn btn-danger", onClick ClickedAddPeriodAbort ] [ text "✖" ]
                , div [] [ text <| Maybe.withDefault "" insert.error ]
                ]


type ViewBody
    = ViewMonthly
    | ViewPeriods


viewBody : Model -> Html Msg
viewBody model =
    htmlList
        [ viewNavigation model.viewBody
        , case model.viewBody of
            ViewPeriods ->
                viewPeriods model.permission model.formYearMonth model.periodAction model.hideBilled model.periods

            ViewMonthly ->
                viewMonthly model.permission model.periodAction model.hideBilled model.periods
        ]


viewNavigation : ViewBody -> Html Msg
viewNavigation body =
    ul [ class "nav nav-tabs" ]
        [ navLink ViewPeriods body
        , navLink ViewMonthly body
        ]


navLink : ViewBody -> ViewBody -> Html Msg
navLink myViewBody activeViewBody =
    let
        linkClass =
            if myViewBody == activeViewBody then
                "nav-link active"

            else
                "nav-link"

        viewText =
            case myViewBody of
                ViewMonthly ->
                    "Monate"

                ViewPeriods ->
                    "Zeiten"
    in
    li [ class "nav-item" ] [ a [ class linkClass, href "#", onClick (ClickedBodyNav myViewBody) ] [ text viewText ] ]


viewPeriods : Permission -> YearMonthSelect -> ModelPeriodAction -> Bool -> List Period.Period -> Html Msg
viewPeriods permission selected action hideBilled periods =
    let
        sorted =
            periods
                |> List.filter (\p -> not (hideBilled && p.billed))
                |> Period.sort

        yearMonthSelect =
            sorted
                |> List.map .start
                |> YearMonth.viewYearMonthSelect timeZone selected SelectedYearMonthFilter
    in
    htmlList
        [ viewHideBilledCheckbox hideBilled
        , yearMonthSelect
        , table [ class "table" ]
            [ viewPeriodHeader permission
            , viewPeriodBody permission selected action sorted
            ]
        ]


viewPeriodHeader : Permission -> Html Msg
viewPeriodHeader permission =
    thead []
        [ tr []
            [ th [ scope "col", class "start" ] [ text "Start" ]
            , th [ scope "col", class "duration" ] [ text "Dauer" ]
            , th [ scope "col", class "euro" ] [ text "Euros" ]
            , th [ scope "col", class "billed" ] [ text "Abgerechnet" ]
            , th [ scope "col", class "comment" ] [ text "Kommentar" ]
            , canWrite permission <| th [ scope "col", class "actions" ] [ text "" ]
            ]
        ]


viewPeriodBody : Permission -> YearMonthSelect -> ModelPeriodAction -> List Period.Period -> Html Msg
viewPeriodBody permission selected action periods =
    let
        filtered =
            Period.filterYearMonth timeZone selected periods

        summary =
            viewPeriodSummary permission filtered

        periodLines =
            List.map (viewPeriodLine permission action) filtered
    in
    tbody []
        (summary :: periodLines)


viewPeriodSummary : Permission -> List Period.Period -> Html Msg
viewPeriodSummary permission periods =
    let
        duration =
            periods
                |> List.map .duration
                |> combineDurations
    in
    tr []
        [ td [] [ text "Gesamt" ]
        , td [] [ text <| durationToTimeString duration ]
        , td [] [ text <| durationToMonyString duration ]
        , td [] [ text "" ]
        , td [] [ text "" ]
        , canWrite permission <| td [] [ text "" ]
        ]


viewPeriodLine : Permission -> ModelPeriodAction -> Period.Period -> Html Msg
viewPeriodLine permission action period =
    case ( action, permission ) of
        ( ActionEdit edit, PermissionWrite ) ->
            if edit.id == period.id then
                viewPeriodEditLine edit

            else
                viewPeriodShowLine permission period

        ( ActionDelete p, PermissionWrite ) ->
            if period == p then
                viewPeriodDeleteLine period

            else
                viewPeriodShowLine permission period

        _ ->
            viewPeriodShowLine permission period


viewPeriodShowLine : Permission -> Period.Period -> Html Msg
viewPeriodShowLine permission period =
    viewPeriodShowElements
        period
        (canWrite permission <| viewActionButtons period)


viewPeriodDeleteLine : Period.Period -> Html Msg
viewPeriodDeleteLine period =
    viewPeriodShowElements
        period
        (td [ class "buttons" ] (viewConfirmButtons "Löschen?"))


viewPeriodEditLine : ModelEdit -> Html Msg
viewPeriodEditLine edit =
    let
        monyString =
            case stringToDuration edit.duration of
                Ok duration ->
                    durationToMonyString duration

                Err _ ->
                    "-"
    in
    tr []
        [ td []
            [ input [ type_ "datetime-local", value edit.start, onInput InsertedActionEditStartTime ] []
            ]
        , td []
            [ input
                [ type_ "text"
                , class "duration-edit"
                , placeholder "Minuten"
                , value edit.duration
                , onInput InsertedActionEditDuration
                ]
                []
            ]
        , td [] [ text monyString ]
        , td []
            [ input
                [ type_ "checkbox"
                , checked edit.billed
                , onCheck CheckedActionEditBilled
                ]
                []
            ]
        , td []
            [ input
                [ type_ "text"
                , placeholder "Kommentar"
                , value edit.comment
                , onInput InsertedActionEditComment
                ]
                []
            ]
        , td [ class "buttons" ] (viewConfirmButtons "Bearbeiten?")
        ]


viewPeriodShowElements : Period.Period -> Html Msg -> Html Msg
viewPeriodShowElements period buttons =
    tr []
        [ td [] [ text <| formatTimeForUser period.start ]
        , td [] [ text <| durationToTimeString period.duration ]
        , td [] [ text <| durationToMonyString period.duration ]
        , td [] [ text <| boolToString period.billed ]
        , td [] [ text period.comment ]
        , buttons
        ]


boolToString : Bool -> String
boolToString b =
    if b then
        "☑"

    else
        "-"


viewActionButtons : Period.Period -> Html Msg
viewActionButtons period =
    td [ class "buttons" ]
        [ button [ type_ "button", class "btn btn-info", onClick (ClickedActionContinue period) ] [ text "→" ]
        , button [ type_ "button", class "btn btn-warning", onClick (ClickedActionEdit period) ] [ text "✎" ]
        , button [ type_ "button", class "btn btn-danger", onClick (ClickedActionDelete period) ] [ text "✖" ]
        ]


viewConfirmButtons : String -> List (Html Msg)
viewConfirmButtons message =
    [ text message
    , button [ type_ "button", class "btn btn-danger", onClick ClickedActionAbort ] [ text "✖" ]
    , button [ type_ "button", class "btn btn-success", onClick ClickedActionSubmit ] [ text "⏎" ]
    ]


viewMonthly : Permission -> ModelPeriodAction -> Bool -> List Period.Period -> Html Msg
viewMonthly permission action hideBilled periods =
    let
        ( lines, mony ) =
            Period.sort periods
                |> Period.byYearMonth timeZone
                |> List.map (viewMonthlyLine permission action hideBilled)
                |> List.unzip

        monySum =
            List.foldl (+) 0 mony
    in
    div []
        [ viewHideBilledCheckbox hideBilled
        , table [ class "table" ]
            [ tbody []
                (tr []
                    [ th [ class "month" ] [ text "Monat" ]
                    , th [ class "time" ] [ text "Zeiten" ]
                    , th [ class "mony" ] [ text "Euro" ]
                    , th [ class "billed" ] [ text "Abgerechnet" ]
                    , canWrite permission <| th [ scope "col", class "actions" ] [ text "" ]
                    ]
                    :: lines
                    ++ [ tr []
                            [ td [] [ text "Gesamt" ]
                            , td [] [ text "" ]
                            , td [ class "mony" ] [ text <| centToString monySum ]
                            , td [] [ text "" ]
                            , canWrite permission <| td [] [ text "" ]
                            ]
                       ]
                )
            ]
        ]


viewHideBilledCheckbox : Bool -> Html Msg
viewHideBilledCheckbox current =
    div []
        [ input
            [ type_ "checkbox"
            , id "hideBilled"
            , checked current
            , onCheck CheckedHideBilled
            ]
            []
        , label [ for "hideBilled" ] [ text "Abgerechnete ausblenden" ]
        ]


viewMonthlyLine : Permission -> ModelPeriodAction -> Bool -> ( String, List Period.Period ) -> ( Html Msg, Int )
viewMonthlyLine permission action hideBilled ( yearMonth, periods ) =
    let
        duration =
            periods
                |> List.map .duration
                |> combineDurations

        billed =
            periods
                |> List.map .billed
                |> combineBool
    in
    if billed == CombinedTrue && hideBilled then
        ( text "", 0 )

    else
        ( tr []
            [ td [] [ text yearMonth ]
            , td [ class "time" ] [ text <| durationToTimeString duration ]
            , td [ class "mony" ] [ text <| durationToMonyString duration ]
            , td [ class "billed" ] [ text <| combinedBoolToString billed ]
            , canWrite permission <| td [ class "buttons" ] (viewMonthlyLineButtons yearMonth action periods billed)
            ]
        , Mony.durationToCent duration
        )


viewMonthlyLineButtons : String -> ModelPeriodAction -> List Period.Period -> CombinedBool -> List (Html Msg)
viewMonthlyLineButtons yearMonth action periods bools =
    let
        actionButtons =
            let
                buttonTrue =
                    button [ type_ "button", class "btn btn-warning", onClick (ClickedActionBilled ( yearMonth, periods )) ] [ text <| boolToString True ]

                buttonFalse =
                    button [ type_ "button", class "btn btn-warning", onClick (ClickedActionUnBilled ( yearMonth, periods )) ] [ text <| boolToString False ]
            in
            case bools of
                CombinedTrue ->
                    [ buttonFalse ]

                CombinedFalse ->
                    [ buttonTrue ]

                _ ->
                    [ buttonTrue, buttonFalse ]
    in
    case action of
        ActionBilled ( ym, _ ) ->
            if ym == yearMonth then
                viewConfirmButtons (yearMonth ++ " abrechnen?")

            else
                actionButtons

        ActionUnBilled ( ym, _ ) ->
            if ym == yearMonth then
                viewConfirmButtons (yearMonth ++ " nicht abrechnen?")

            else
                actionButtons

        _ ->
            actionButtons


viewFooter : Html Msg
viewFooter =
    footer [ class "fixed-bottom container" ]
        [ a [ href "https://github.com/ostcar/timer" ] [ text "github" ]
        , text " · "
        , a [ href "#", class "link-primary", onClick ClickedLogout ] [ text "logout" ]
        ]


subscriptions : Model -> Sub Msg
subscriptions _ =
    Time.every 1000 CurrentTime
